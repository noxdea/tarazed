# frozen_string_literal: true

require "io/console"
require "shellwords"

module Tarazed
  class PTY
    # Ruby has no tcgetpgrp. Linux has its own number for the request, and the BSDs and macOS share one.
    TIOCGPGRP = RUBY_PLATFORM.include?("linux") ? 0x540f : 0x40047477
    private_constant :TIOCGPGRP

    attr_reader :reader, :writer, :pid, :grid, :vt, :initial_cwd, :command_name

    def initialize(command: ENV.fetch("SHELL", "/bin/sh"), cwd: Dir.pwd, columns: 80, rows: 24, env: {},
      scrollback: 10_000, queue_limit_bytes: 8_388_608, command_history_limit: 1_000, on_command: nil)
      unless queue_limit_bytes.is_a?(Integer) && queue_limit_bytes.positive?
        raise ArgumentError, "terminal queue limit must be a positive integer"
      end

      @initial_cwd = File.expand_path(cwd)
      executable = if command.is_a?(Array)
        command.first
      elsif Gem.win_platform?
        value = command.to_s.lstrip
        value.start_with?('"') ? value[/\A"([^"]*)"/, 1] : value.split(/\s/, 2).first
      else
        Shellwords.split(command.to_s).first
      end
      executable = executable.to_s.tr("\\", "/") if Gem.win_platform?
      @command_name = File.basename(executable.to_s)
      @grid = Grid.new(columns: columns, rows: rows, scrollback: scrollback)
      if Gem.win_platform?
        require_relative "windows/conpty"
        command = nil if command == "/bin/sh"
        @native = Windows::ConPTY.new(command: command, cwd: cwd, columns: columns, rows: rows, env: env)
        @pid = @native.pid
        @vt = VT.new(grid, command_limit: command_history_limit, on_command: on_command) { |bytes| write(bytes) }
        return
      end

      require "pty"
      arguments = command.is_a?(Array) ? command : Shellwords.split(command)
      raise ArgumentError, "terminal command required" if arguments.empty?

      @reader, @writer, @pid = ::PTY.spawn({"TERM" => "xterm-256color", "COLORTERM" => "truecolor"}.merge(env),
        *arguments, chdir: cwd)
      @reader.binmode
      @writer.binmode
      @writer.sync = true
      @vt = VT.new(grid, command_limit: command_history_limit, on_command: on_command) { |bytes| reply(bytes) }
      resize(columns: columns, rows: rows)
      @queue, @queue_bytes, @queue_limit_bytes = [], 0, queue_limit_bytes
      @queue_lock, @queue_ready = Mutex.new, ConditionVariable.new
      start_reader
    end

    # nil means EOF; an empty String means that no data was ready yet.
    def read(timeout: 0, max_bytes: 65_536, max_seconds: nil)
      unless max_bytes.is_a?(Integer) && max_bytes.positive?
        raise ArgumentError, "terminal read limit must be a positive integer"
      end
      raise ArgumentError, "terminal read timeout must be nonnegative" unless timeout.is_a?(Numeric) && timeout >= 0
      unless max_seconds.nil? || max_seconds.is_a?(Numeric) && max_seconds >= 0
        raise ArgumentError, "terminal parse budget must be nonnegative"
      end
      return nil if @eof
      if @native
        wait_until = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        sleep 0.005 until @native.pending? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= wait_until
        data = @native.read_available(limit: max_bytes)
        data ? vt.feed(data) : @eof = true
        return data
      end

      deadline = max_seconds && Process.clock_gettime(Process::CLOCK_MONOTONIC) + max_seconds
      data = +"".b
      loop do
        break if data.bytesize >= max_bytes || deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        piece = @queue_lock.synchronize do
          if data.empty? && @queue.empty? && !@reader_eof && timeout.positive?
            @queue_ready.wait(@queue_lock, timeout)
          end
          if @queue.empty?
            @eof = true if @reader_eof
            nil
          else
            chunk = @queue.shift
            take = [max_bytes - data.bytesize, chunk.bytesize, 16_384].min
            result = chunk.byteslice(0, take)
            @queue.unshift(chunk.byteslice(take..)) if take < chunk.bytesize
            @queue_bytes -= take
            @queue_ready.broadcast
            result
          end
        end
        break unless piece

        vt.feed(piece)
        data << piece
      end
      @eof && data.empty? ? nil : data
    end

    def pending? = @native ? @native.pending? : @queue_lock.synchronize { !@queue.empty? }
    def write(bytes) = @native ? @native.write(bytes) : writer.write(bytes)
    def paste(text) = write(vt.paste(text))
    def key(name, **modifiers) = write(vt.key(name, **modifiers))
    def mouse(**event) = write(vt.mouse(**event))

    def resize(columns:, rows:)
      dimensions = [columns, rows]
      return self if @pty_size == dimensions

      vt.resize(columns: columns, rows: rows) unless grid.columns == columns && grid.rows == rows
      @native ? @native.resize(columns, rows) : reader.winsize = [rows, columns]
      @pty_size = dimensions
      self
    end

    def busy?
      !@native && alive? && foreground_group != pid
    rescue IOError, SystemCallError
      false
    end

    def foreground_process_name(now: Process.clock_gettime(Process::CLOCK_MONOTONIC))
      return @foreground_name if @foreground_checked && now - @foreground_checked < 1

      @foreground_checked = now
      group = foreground_group unless @native
      value = if group && group != pid && File.file?("/proc/#{group}/comm")
        File.read("/proc/#{group}/comm")
      elsif group && group != pid
        IO.popen(["ps", "-o", "comm=", "-p", group.to_s], &:read)
      end
      @foreground_name = value&.strip&.then { |name| File.basename(name) unless name.empty? }
    rescue IOError, SystemCallError
      @foreground_name = nil
    end

    def status = @native ? @native.status : @status

    def signal(name = "INT")
      return @native.write("\x03") if @native && name == "INT"
      if @native
        @native.close
        return false
      end

      Process.kill(name, -pid)
    rescue Errno::ESRCH, Errno::EPERM
      begin
        Process.kill(name, pid)
      rescue Errno::ESRCH, Errno::EPERM
        false
      end
    end

    def alive?
      return @native.alive? if @native
      return false if @status

      result = Process.waitpid2(pid, Process::WNOHANG)
      @status = result.last if result
      !result
    rescue Errno::ECHILD
      false
    end

    def close
      if @native
        @native.close
        @eof = true
        return self
      end

      @closing = true
      @queue_lock.synchronize { @queue_ready.broadcast }
      signal("HUP") if alive?
      reader.close unless reader.closed?
      writer.close unless writer.closed?
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
      sleep 0.01 while alive? && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      if alive?
        signal("KILL")
        _, @status = Process.waitpid2(pid)
      end
      @reader_thread&.join(0.2)
      @eof = true
      self
    rescue Errno::ECHILD, IOError
      self
    end

    private

    def foreground_group
      group = [0].pack("i")
      reader.ioctl(TIOCGPGRP, group)
      # Zero means that no program has the terminal.
      group.unpack1("i").nonzero? || pid
    end

    # A child can ask a question and exit before the answer is written. Its remaining output still counts.
    def reply(bytes)
      write(bytes)
    rescue Errno::EIO, IOError
      nil
    end

    def start_reader
      @reader_thread = Thread.new do
        loop do
          data = reader.readpartial(65_536)
          @queue_lock.synchronize do
            @queue_ready.wait(@queue_lock) while !@closing && @queue_bytes >= @queue_limit_bytes
            break if @closing

            @queue << data
            @queue_bytes += data.bytesize
            @queue_ready.broadcast
          end
        end
      rescue Errno::EIO, EOFError, IOError
        nil
      ensure
        @queue_lock.synchronize do
          @reader_eof = true
          @queue_ready.broadcast
        end
      end
    end
  end
end
