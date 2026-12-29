# frozen_string_literal: true

require_relative "test_helper"

class ShellIntegrationTest < Minitest::Test
  def test_tracks_split_command_markers_cwd_and_bounded_history
    completed = []
    grid = Tarazed::Grid.new(columns: 20, rows: 3, scrollback: 2)
    vt = Tarazed::VT.new(grid, command_limit: 2, on_command: ->(command) { completed << command })

    bytes = "\e]7;file://host/tmp/a%20b\e\\" + command_sequence("echo 日本", "one", 0) +
      command_sequence("false", "two", 1) + command_sequence("true", "three", 0)
    bytes.bytes.each { |byte| vt.feed(byte.chr) }

    assert_equal Gem.win_platform? ? "//host/tmp/a b" : "/tmp/a b", vt.cwd
    assert_equal [2, 3], vt.commands.map(&:id)
    assert_equal ["false", "true"], vt.commands.map(&:input)
    assert_equal [1, 0], vt.commands.map(&:exit_status)
    assert_equal 3, completed.length
    assert completed.all?(&:frozen?)
    assert vt.commands.all? { |command| command.started_at.is_a?(Time) && command.finished_at >= command.started_at }
    assert vt.commands.all? { |command| command.output_range.cover?(command.prompt_row) }
    assert_raises(FrozenError) { vt.commands.last.input << "!" }
    assert vt.commands.last.output_range.frozen?
    assert vt.commands.last.started_at.frozen?
    assert vt.commands.last.finished_at.frozen?
    assert_operator grid.history_row, :>, grid.rows
  end

  def test_rejects_malformed_markers_and_cwd_values_then_recovers
    vt = Tarazed::VT.new(command_limit: 1)
    vt.feed("\e]7;file:///safe\a")
    vt.feed("\e]7;file:///bad%00path\a\e]7;file://user@host/tmp\a")
    vt.feed("\e]7;file:///bad\xff\a".b)
    assert_equal "/safe", vt.cwd

    vt.feed("\e]133;A\a$ \e]133;B\abad\e]133;D;0\a")
    assert_empty vt.commands
    vt.feed("\e]133;C\a\e]133;D;-1\a\e]133;D;4294967296\a\e]133;D;0;ignored\a")
    assert_empty vt.commands
    vt.feed("\e]133;D;7\a")
    assert_equal 7, vt.commands.first.exit_status
    assert_equal "bad", vt.commands.first.input

    assert_raises(ArgumentError) { Tarazed::VT.new(command_limit: -1) }
  end

  def test_zero_history_still_delivers_completed_commands
    completed = []
    vt = Tarazed::VT.new(command_limit: 0, on_command: ->(command) { completed << command })
    vt.feed(command_sequence("pwd", "/tmp", 0))

    assert_empty vt.commands
    assert_equal ["pwd"], completed.map(&:input)
  end

  def test_clear_commands_discards_completed_and_pending_history
    vt = Tarazed::VT.new
    vt.feed(command_sequence("done", "output", 0))
    vt.feed("\e]133;A\a$ \e]133;B\apending\e]133;C\a")

    assert_same vt, vt.clear_commands
    assert_empty vt.commands
    vt.feed("\e]133;D;1\a")
    assert_empty vt.commands
  end

  def test_command_input_preserves_soft_wraps_and_utf8_cap
    exact = Tarazed::VT.new(Tarazed::Grid.new(columns: 2, rows: 2))
    exact.feed("\e]133;A\a>>\e]133;B\a\e]133;C\a\e]133;D;0\a")
    assert_empty exact.commands.first.input

    grid = Tarazed::Grid.new(columns: 80, rows: 4, scrollback: 1_000)
    vt = Tarazed::VT.new(grid)
    input = ("a" * 65_535) + "日"
    vt.feed("\e]133;A\a\e]133;B\a#{input}\e]133;C\a\e]133;D;0\a")

    captured = vt.commands.first.input
    assert_equal "a" * 65_535, captured
    assert captured.valid_encoding?
    refute_includes captured, "\n"
  end

  def test_command_input_keeps_all_retained_cells_after_earlier_rows_are_evicted
    grid = Tarazed::Grid.new(columns: 4, rows: 2, scrollback: 1)
    vt = Tarazed::VT.new(grid)
    vt.feed("\e]133;A\a$ \e]133;B\aabcdefghijklmnop\e]133;C\a\e]133;D;0\a")

    assert_equal "ghijklmnop", vt.commands.first.input
  end

  def test_duplicate_input_marker_does_not_discard_already_captured_input
    vt = Tarazed::VT.new
    vt.feed("\e]133;A\a$ \e]133;B\aone\e]133;B\atwo\e]133;C\a\e]133;D;0\a")

    assert_equal "onetwo", vt.commands.first.input
  end

  def test_windows_cwd_normalizes_local_drives_and_remote_shares
    vt = Tarazed::VT.new
    Gem.stub(:win_platform?, true) do
      vt.feed("\e]7;file:///C:/Users/me\a")
      assert_equal "C:/Users/me", vt.cwd
      vt.feed("\e]7;file://server/share/work\a")
      assert_equal "//server/share/work", vt.cwd
    end
  end

  def test_resizing_while_on_alternate_screen_preserves_primary_history_rows
    grid = Tarazed::Grid.new(columns: 4, rows: 4, scrollback: 10)
    vt = Tarazed::VT.new(grid)
    vt.feed("a\r\nb\r\nc\r\nd")
    original_row = grid.history_row

    grid.alternate(true)
    grid.resize(columns: 4, rows: 2)
    grid.alternate(false)

    assert_equal original_row, grid.history_row
    assert_equal 2, grid.scrollback.total
  end

  def test_shell_snippets_are_discoverable_and_contain_all_markers
    %i[bash zsh fish].each do |shell|
      path = Tarazed::ShellIntegration.path("/bin/#{shell}")
      assert File.file?(path)
      assert_equal File.binread(path), Tarazed::ShellIntegration.read(shell)
      assert_includes File.binread(path), "133;A"
      assert_includes File.binread(path), "133;B"
      assert_includes File.binread(path), "133;C"
      assert_includes File.binread(path), "133;D"
      assert_includes File.binread(path), "\\e]7;file://"
    end
    assert_equal Tarazed::ShellIntegration.path("bash"), Tarazed::ShellIntegration.path("BASH.EXE")
    assert_raises(ArgumentError) { Tarazed::ShellIntegration.path("sh") }
  end

  # Runs commands with these prompts, inputs, and outputs, and returns the last one.
  def command(before = "", columns: 10, rows: 4, scrollback: 20, input: "ls", after: "")
    @grid = Tarazed::Grid.new(columns: columns, rows: rows, scrollback: scrollback)
    @vt = Tarazed::VT.new(@grid)
    @vt.feed("#{before}\e]133;A\a$ \e]133;B\a#{input}\e]133;C\a#{after}")
    yield if block_given?
    @vt.feed("\e]133;D;0\a")
    @vt.commands.last
  end

  def test_the_input_is_what_the_screen_shows
    {"ls" => "ls", "ls  " => "ls", "" => "", "12345678" => "12345678", "123456789a" => "123456789a", "a\r\nb" => "a\nb", "a\r\n" => "a", "a\r\n\r\n" => "a", "日本" => "日本", "abc\b\b\e[K" => "a"}.each do |typed, input|
      assert_equal input, command(input: typed).input, typed.inspect
    end
    # The prompt fills its row, so the input starts on the next one.
    exact = Tarazed::VT.new(Tarazed::Grid.new(columns: 2, rows: 3))
    exact.feed("\e]133;A\a>>\e]133;B\aab\e]133;C\a\e]133;D;0\a")
    assert_equal "ab", exact.commands.first.input
    exact.feed("\r\n\e]133;A\a>\e]133;C\a\e]133;D;0\a")
    assert_equal "", exact.commands.last.input
    exact.feed("\r\n\r\n\e]133;A\a>\e]133;B\a\e[H\e]133;C\a\e]133;D;0\a")
    assert_equal "", exact.commands.last.input
    exact.feed("\e]133;C\a\e]133;D;0\a\e]133;B\a")
    assert_equal 3, exact.commands.length
  end

  def test_the_rows_of_a_command
    recorded = command("a\r\nb\r\n", after: "\r\nx\r\ny\r\n")
    assert_equal [2, 2..5], [recorded.prompt_row, recorded.output_range]
    recorded = command("a\r\nb\r\n", after: "\r\nx\r\n") { @vt.feed("\e]133;B\a\e]133;C\a\e]133;A;x=1\a") }
    assert_nil recorded
    @vt.feed("\e]133;B;x\ab\e]133;C;y\a\e]133;D;0\a")
    assert_equal ["b", 4], [@vt.commands.last.input, @vt.commands.last.prompt_row]
  end

  def test_a_command_keeps_the_directory_it_started_in
    recorded = command("\e]7;file:///first\a") { @vt.feed("\e]7;file:///second\a") }
    assert_equal ["/first", "/second"], [recorded.cwd, @vt.cwd]
    assert_equal "/second", command { @vt.feed("\e]7;file:///second\a") }.cwd
    assert_nil command.cwd
  end

  def test_the_exit_status
    statuses = %w[0 1 255 4294967295].map do |status|
      command { @vt.feed("\e]133;D;4294967296\a\e]133;D;x\a\e]133;D\a\e]133;D;00000000001\a\e]133;D;#{status}\a") }.exit_status
    end
    assert_equal [0, 1, 255, 4_294_967_295], statuses
  end

  # A shell can be resized between its prompt and the end of the command.
  def test_a_running_command_moves_with_its_rows
    recorded = command("0123456789abcdef\r\n", rows: 6, after: "\r\nx\r\n") { @vt.resize(columns: 5, rows: 6) }
    assert_equal [4, 4..6, "ls"], [recorded.prompt_row, recorded.output_range, recorded.input]

    vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 10, rows: 8))
    vt.feed("0123456789abcdef\r\n\e]133;A\a$ ")
    vt.resize(columns: 8, rows: 8)
    vt.feed("\e]133;B\ab\e]133;C\a\e]133;D;0\a")
    assert_equal [2, "b"], [vt.commands.last.prompt_row, vt.commands.last.input]
    vt.feed("\r\n\e]133;A\a$ \e]133;B\ac")
    vt.resize(columns: 16, rows: 8)
    vt.feed("d\e]133;C\a\e]133;D;0\a")
    assert_equal [2, "cd"], [vt.commands.last.prompt_row, vt.commands.last.input]
    assert_equal 1, vt.commands.first.prompt_row
  end

  def test_long_input_is_cut
    [[65_536, 65_536], [65_537, 65_536], [70_000, 65_536]].each do |length, kept|
      assert_equal kept, command(columns: 80, scrollback: 1_000, input: "a" * length).input.length
    end
  end

  private

  def command_sequence(input, output, status)
    "\e]133;A\e\\$ \e]133;B\e\\#{input}\e]133;C\e\\\r\n#{output}\r\n\e]133;D;#{status}\a"
  end
end
