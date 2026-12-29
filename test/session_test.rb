# frozen_string_literal: true

require_relative "test_helper"

class SessionTest < Minitest::Test
  def test_pumps_a_child_into_screen_and_command_history
    output = "\e]7;file:///tmp\e\\\e]133;A\e\\$ \e]133;B\e\\echo ok\e]133;C\e\\\r\nok\r\n\e]133;D;0\a"
    child = "STDOUT.binmode; STDOUT.write(#{output.dump}); STDOUT.flush"
    session = Tarazed::Session.new(command: [RbConfig.ruby, "-e", child], columns: 40, rows: 4)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    while session.commands.empty? && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      session.pump(timeout: 0.1)
    end

    assert_same session.grid, session.screen
    assert_equal "/tmp", session.cwd
    assert_equal "echo ok", session.commands.first.input
    assert_includes session.screen.text, "ok"
  ensure
    session&.close
  end

  def test_a_session_passes_on_what_the_user_does
    skip "uses a POSIX child command" if Gem.win_platform?

    Dir.mktmpdir do |directory|
      child = 'require "io/console"; STDIN.raw!; STDOUT.write("\e[?2004h\e[?1000h\e[?1006hready"); 60.times { STDOUT.write(STDIN.readpartial(99).dump) }'
      session = Tarazed::Session.new(command: [RbConfig.ruby, "-e", child], env: {"RUBYOPT" => nil, "BUNDLER_SETUP" => nil}, cwd: directory, columns: 40, rows: 6)
      wait = lambda do |text|
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
        until session.screen.text.delete("\n").include?(text)
          raise "#{text} is missing in #{session.screen.text}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          session.pump(timeout: 0.1)
        end
      end
      wait.call("ready")
      assert_equal [directory, false], [session.cwd, session.pump]
      {-> { session.input("ab") } => "ab", -> { session.key("c", control: true) } => "\x03", -> { session.paste("p") } => "\e[200~p\e[201~", -> { session.mouse(button: :left, column: 1, row: 2) } => "\e[<0;2;3M"}.each do |action, bytes|
        assert_equal bytes.bytesize, action.call
        wait.call(bytes.dump)
      end
      session.vt.feed("\e]133;A\a\e]133;B\ax\e]133;C\a\e]133;D;0\a")
      assert_equal 1, session.commands.length
      assert_same session, session.clear_commands
      assert_empty session.commands
      assert_same session, session.close
      assert_nil session.read
      refute session.pump
    ensure
      session&.close
    end
  end
end
