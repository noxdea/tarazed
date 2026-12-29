# frozen_string_literal: true

require_relative "test_helper"

class PTYTest < Minitest::Test
  def test_real_process_input_resize_and_cleanup
    child = <<~'RUBY'
      require "io/console"
      STDIN.binmode
      STDOUT.binmode
      STDOUT.sync = true
      STDOUT.write("\e[32mready\e[0m\r\n")
      answer = STDIN.gets.chomp
      STDOUT.write("reply:#{answer}\r\n#{STDOUT.winsize.join(' ')}\r\n")
    RUBY
    terminal = Tarazed::PTY.new(command: [RbConfig.ruby, "-e", child], columns: 40, rows: 8)
    output = +""
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    until output.include?("ready")
      raise "PTY did not start" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      output << terminal.read(timeout: 0.1).to_s
    end
    terminal.resize(columns: 50, rows: 10)
    terminal.write("hello\r")
    until output.include?("reply:hello") && output.include?("10 50") || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      chunk = terminal.read(timeout: 0.1)
      break unless chunk

      output << chunk
    end
    assert_includes output, "reply:hello"
    assert_includes output, "10 50"
    assert_includes terminal.grid.text, "ready"
    ready_row = terminal.grid.lines.index("ready")
    assert_equal 2, terminal.grid[ready_row, 0].foreground
    terminal.close
    refute terminal.alive?
  ensure
    terminal&.close
  end

  def test_reader_queue_applies_backpressure_without_losing_output
    skip "uses the POSIX reader queue" if Gem.win_platform?

    size = 100_000
    terminal = Tarazed::PTY.new(command: [RbConfig.ruby, "-e", "STDOUT.write(\"\\0\" * #{size})"],
      queue_limit_bytes: 65_536)
    total = 0
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    while total < size
      chunk = terminal.read(timeout: 0.05, max_bytes: 32_768, max_seconds: 0.004)
      break unless chunk

      total += chunk.count("\0")
      raise "PTY output timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    end
    assert_equal size, total
  ensure
    terminal&.close
  end

  def test_windows_real_process_output_reaches_eof_after_natural_exit
    skip "uses the Windows ConPTY backend" unless Gem.win_platform?

    child = "STDOUT.binmode; STDOUT.write('~' * 32768); STDOUT.write('EOF')"
    terminal = Tarazed::PTY.new(command: [RbConfig.ruby, "-e", child])
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    loop do
      chunk = terminal.read(max_bytes: 4_096, max_seconds: 0.004)
      break unless chunk

      raise "ConPTY output did not reach EOF" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.001 if chunk.empty?
    end

    history_rows = terminal.grid.scrollback.length + terminal.grid.rows
    rendered = terminal.grid.selection([0, 0], [terminal.grid.columns, history_rows - 1], history: true)
    assert_equal 32_768, rendered.count("~")
    assert_includes rendered, "EOF"
    refute terminal.alive?
  ensure
    terminal&.close
  end

  def test_validates_read_and_queue_limits
    assert_raises(ArgumentError) { Tarazed::PTY.new(command: [RbConfig.ruby, "-e", ""], queue_limit_bytes: 0) }
    skip "uses a POSIX child command" if Gem.win_platform?

    terminal = Tarazed::PTY.new(command: [RbConfig.ruby, "-e", "sleep 0.1"])
    assert_raises(ArgumentError) { terminal.read(max_bytes: 0) }
    assert_raises(ArgumentError) { terminal.read(timeout: -1) }
    assert_raises(ArgumentError) { terminal.read(max_seconds: -1) }
  ensure
    terminal&.close
  end

  def test_reply_to_an_exited_child_does_not_lose_its_output
    skip "uses a POSIX child command" if Gem.win_platform?

    terminal = Tarazed::PTY.new(command: [RbConfig.ruby, "-e", 'STDOUT.write("before\e[6nafter")'])
    Process.waitpid(terminal.pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    nil while terminal.read(timeout: 0.05) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

    assert_includes terminal.grid.text, "beforeafter"
  ensure
    terminal&.close
  end

  def test_command_name_excludes_string_arguments
    skip "uses a POSIX child command" if Gem.win_platform?

    command = "#{Shellwords.escape(RbConfig.ruby)} -e #{Shellwords.escape('sleep 0.1')}"
    terminal = Tarazed::PTY.new(command: command)

    assert_equal File.basename(RbConfig.ruby), terminal.command_name
  ensure
    terminal&.close
  end

  def test_reading_from_the_windows_backend_waits_for_the_timeout
    native = Struct.new(:data) do
      def pending? = !data.empty?
      def read_available(limit:) = data.shift || ""
    end.new([])
    terminal = Tarazed::PTY.allocate
    terminal.instance_variable_set(:@native, native)
    terminal.instance_variable_set(:@vt, Tarazed::VT.new(Tarazed::Grid.new(columns: 10, rows: 2)))
    elapsed = lambda do |timeout, expected|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal expected, terminal.read(timeout: timeout)
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end

    assert_operator elapsed.call(0.05, ""), :>=, 0.05
    native.data << "a"
    assert_operator elapsed.call(30, "a"), :<, 10
    writer = Thread.new { sleep 0.02; native.data << "b" }
    assert_operator elapsed.call(30, "b"), :<, 10
    writer.join
  end

  def test_signal_falls_back_to_the_child_when_its_process_group_is_unavailable
    terminal = Tarazed::PTY.allocate
    terminal.instance_variable_set(:@pid, 123)
    targets = []
    killer = lambda do |_name, target|
      targets << target
      raise Errno::EPERM if target.negative?

      1
    end

    assert_equal 1, Process.stub(:kill, killer) { terminal.signal }
    assert_equal [-123, 123], targets
  end

  # Without the options that Bundler sets, which can print warnings.
  def spawn_ruby(child, env: {}, **options)
    skip "uses a POSIX child command" if Gem.win_platform?

    @terminal = Tarazed::PTY.new(command: [RbConfig.ruby, "-e", child], env: {"RUBYOPT" => nil, "BUNDLER_SETUP" => nil}.merge(env), **options)
  end

  def teardown = @terminal&.close

  # Reads until the condition holds, and returns the pieces.
  def read_until(timeout: 0.05, **options)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    pieces = []
    until yield(pieces)
      raise "missing in #{pieces.inspect}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      pieces << @terminal.read(timeout: timeout, **options)
    end
    pieces
  end

  def test_the_child_starts_with_the_size_the_directory_and_the_environment
    skip "uses a POSIX child command" if Gem.win_platform?

    Dir.mktmpdir do |directory|
      child = 'require "io/console"; puts [STDOUT.winsize, Dir.pwd, ENV["TERM"], ENV["COLORTERM"], ENV["X"]].inspect'
      spawn_ruby(child, columns: 30, rows: 7, cwd: directory, env: {"X" => "y", "TERM" => "dumb"})
      output = read_until { |pieces| pieces.last.nil? && !pieces.empty? }.join
      assert_equal [[7, 30], File.realpath(directory), "dumb", "truecolor", "y"].inspect, output.strip
      assert_equal [directory, File.basename(RbConfig.ruby)], [@terminal.initial_cwd, @terminal.command_name]
    end
    assert_raises(ArgumentError) { Tarazed::PTY.new(command: "") }
    assert_raises(ArgumentError) { Tarazed::PTY.new(command: []) }
  end

  def test_output_comes_in_pieces_and_ends_once
    spawn_ruby('STDOUT.write("0123456789" * 5_000); STDOUT.flush; STDIN.gets')
    pieces = read_until(max_bytes: 700) { |list| list.join.length == 50_000 }
    assert_equal [700, "0123456789" * 5_000, Encoding::BINARY], [pieces.map(&:bytesize).max, pieces.join, pieces.first.encoding]
    assert_equal ["", false, true], [@terminal.read, @terminal.pending?, @terminal.alive?]
    @terminal.write("\r")
    read_until { |list| !list.empty? && list.last.nil? }
    assert_nil @terminal.read
    read_until { !@terminal.alive? }
    assert_equal [0, @terminal.pid], [@terminal.status.exitstatus, @terminal.status.pid]
  end

  def test_a_read_can_wait_and_give_up
    spawn_ruby('STDIN.gets; STDOUT.write("x"); STDIN.gets')
    clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    started = clock.call
    assert_equal "", @terminal.read(timeout: 0.1)
    assert_operator clock.call - started, :>=, 0.09
    @terminal.write("\n")
    sleep 0.01 until @terminal.pending?
    assert_equal ["", true], [@terminal.read(max_seconds: 0), @terminal.pending?]
    started = clock.call
    assert_includes @terminal.read(timeout: 60), "x"
    assert_operator clock.call - started, :<, 30
  end

  # A shell that has shown its prompt.
  def shell
    skip "uses a POSIX shell" if Gem.win_platform?

    @terminal = Tarazed::PTY.new(command: ["/bin/sh", "-i"], env: {"ENV" => "", "PS1" => "prompt "})
    read_until { @terminal.grid.text.include?("prompt") }
  end

  def test_a_shell_is_busy_while_it_runs_a_program
    shell
    refute @terminal.busy?
    @terminal.write("sleep 30\r")
    read_until { @terminal.busy? }
    @terminal.write("\x03")
    read_until { !@terminal.busy? }
  end

  def test_the_name_of_the_foreground_program
    shell
    assert_nil @terminal.foreground_process_name(now: 0)
    @terminal.write("sleep 30\r")
    # A process that has just started can still have the name of the shell.
    now = 0
    read_until { @terminal.foreground_process_name(now: now += 2) == "sleep" }
    @terminal.write("\x03")
    read_until { !@terminal.busy? }
    assert_equal ["sleep", nil], [@terminal.foreground_process_name(now: now + 0.9), @terminal.foreground_process_name(now: now + 1)]
  end

  def test_closing_ends_a_child_that_ignores_the_hangup
    spawn_ruby('trap("HUP", "IGNORE"); STDOUT.write("ready"); STDOUT.flush; sleep 60')
    read_until { |list| list.join.include?("ready") }
    assert_same @terminal, @terminal.close
    assert_equal [false, true, Signal.list["KILL"]], [@terminal.alive?, @terminal.status.signaled?, @terminal.status.termsig]
    assert_equal [nil, true, true], [@terminal.read, @terminal.reader.closed?, @terminal.writer.closed?]
    assert_same @terminal, @terminal.close
    refute @terminal.busy?
  end

  def test_closing_does_not_wait_for_unread_output
    spawn_ruby('loop { STDOUT.write("x" * 4_096) }', queue_limit_bytes: 10_000)
    read_until { |list| list.join.length > 4_096 }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @terminal.close
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 10
    assert_equal Signal.list["HUP"], @terminal.status.termsig
    assert_nil @terminal.read
  end

  def test_signals_reach_the_child
    spawn_ruby('trap("INT") { STDOUT.write("interrupted"); STDOUT.flush }; STDOUT.write("ready"); STDOUT.flush; loop { sleep 1 }')
    read_until { |list| list.join.include?("ready") }
    @terminal.signal
    read_until { |list| list.join.include?("interrupted") }
    @terminal.signal("TERM")
    read_until { !@terminal.alive? }
    refute @terminal.signal
  end
end
