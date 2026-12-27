# frozen_string_literal: true

require_relative "test_helper"

class SequenceTest < Minitest::Test
  def setup
    @grid = Tarazed::Grid.new(columns: 20, rows: 5)
    @vt = Tarazed::VT.new(@grid)
  end

  # Programs probe terminals with these. None of them may act like the plain sequence with the same final byte.
  def test_private_and_intermediate_sequences_do_not_alias_plain_ones
    @vt.feed("top\r\nabcdef\e[2;4H")
    ["\e[?u", "\e[>1u", "\e[<u", "\e[=1;1u", "\e[?1;1;0S", "\e[?1s", "\e[?5W", "\e[>4;1m", "\e[2 q", "\e[>0q",
      "\e[2 @", "\e[2 A", "\e[1;1;2;2$r", "\e[1;1;2;2;1$x", "\e[3?1H", "\e[1\"q"].each do |sequence|
      @vt.feed(sequence)
      assert_equal ["top", "abcdef", "", "", ""], @grid.lines, sequence.inspect
      assert_equal [3, 1], [@grid.cursor_x, @grid.cursor_y], sequence.inspect
      assert_equal [0, 4], [@grid.scroll_top, @grid.scroll_bottom], sequence.inspect
    end
  end

  def test_control_characters_of_iso_8859_are_dropped
    @vt.feed("a\u0084b\u009b31mc")
    assert_equal ["ab31mc", ""], @grid.lines.first(2)
    assert_nil @grid[0, 5].foreground
  end

  def test_titles_and_modes_are_saved_and_restored
    @vt.feed("\e]2;shell\a\e[22;0t\e]2;editor\a\e[22;1t\e[23;1t")
    assert_equal "editor", @vt.title
    @vt.feed("\e[23;0t")
    assert_equal "shell", @vt.title
    @vt.feed("\e[23t\e[1;3H\e[?25;1000;1;6s\e[?25l\e[?1000h\e[?25;1000;1;6;5r")
    assert_equal "shell", @vt.title
    assert @grid.cursor_visible
    refute @vt.modes[1000]
    assert_equal 2, @grid.cursor_x, "a mode that did not change has no side effect"
  end

  def test_each_screen_keeps_its_saved_cursor
    @vt.feed("\e[2;3H\e7\e[?47h\e[4;5H\e7\e[?47l\e8")
    assert_equal [2, 1], [@grid.cursor_x, @grid.cursor_y]
    @vt.feed("\e[?47h\e8")
    assert_equal [4, 3], [@grid.cursor_x, @grid.cursor_y]
  end

  def test_escape_intermediates_consume_their_final_byte
    @vt.feed("a\e*B\e+0\e F\e-A\e(%5\e%Gb")
    assert_equal "ab", @grid.lines.first
  end

  def test_any_escape_ends_an_unterminated_string
    @vt.feed("\e]2;lost\e[31mred\e]2;kept\a")
    assert_equal "red", @grid.lines.first
    assert_equal 1, @grid[0, 0].foreground
    assert_equal "kept", @vt.title
  end

  def test_osc_strings_drop_control_characters
    @vt.feed("\e]2;a\r\nb\a")
    assert_equal "ab", @vt.title
  end

  def test_device_attribute_replies_are_not_answered
    @vt.feed("\e[?1;2c\e[>0;1;0c\e[c\e[>c")
    assert_equal ["\e[?1;2c", "\e[>0;1;0c"], @vt.replies
  end

  def test_ansi_and_private_modes_are_separate
    @vt.feed("\e[1h\e[?20h")
    assert_equal "\e[A", @vt.key(:up)
    @vt.feed("a\nb")
    assert_equal ["a", " b"], @grid.lines.first(2)
    @vt.feed("\e[20h\nc")
    assert_equal "c", @grid.lines[2]
  end

  def test_mode_queries_distinguish_supported_modes
    @vt.feed("\e[?2026$p\e[?2026h\e[?2026$p\e[?9999h\e[?9999$p\e[4$p\e[?2027$p")
    assert_equal ["\e[?2026;2$y", "\e[?2026;1$y", "\e[?9999;0$y", "\e[4;2$y", "\e[?2027;3$y"], @vt.replies
  end

  def test_cursor_report_is_relative_to_the_origin
    @vt.feed("\e[2;4r\e[?6h\e[2;3H\e[6n")
    assert_equal ["\e[2;3R"], @vt.replies
  end

  def test_soft_reset_keeps_the_screen_and_cursor
    @vt.feed("text\e[2;4r\e[?1h\e(0\e[7m\e[3;5H\e[!pq")
    assert_equal ["text", "", "    q", "", ""], @grid.lines
    assert_equal [0, 4], [@grid.scroll_top, @grid.scroll_bottom]
    assert_empty @grid[2, 4].attributes
    assert_equal "\e[A", @vt.key(:up)
  end

  def test_sgr_underline_off_and_truncated_colors
    @vt.feed("\e[4:3ma\e[4:0mb\e[38;5mc\e[48;2;1;2md")
    assert_equal({underline: 3}, @grid[0, 0].attributes)
    (1..3).each { |column| assert_empty @grid[0, column].attributes }
    assert_nil @grid[0, 3].background
  end

  def test_cursor_style_is_tracked_reported_and_reset
    assert_nil @grid.cursor_shape
    {1 => [:block, true], 2 => [:block, false], 3 => [:underline, true], 4 => [:underline, false],
     5 => [:bar, true], 6 => [:bar, false], 0 => [nil, nil]}.each do |style, expected|
      @vt.feed("\e[#{style} q\eP$q q\e\\")
      assert_equal expected, [@grid.cursor_shape, @grid.cursor_blink]
      assert_equal "\eP1$r#{style} q\e\\", @vt.replies.last
    end
    @vt.feed("\e[5 q\e[99 q")
    assert_equal :bar, @grid.cursor_shape
    ["\e[!p", "\ec"].each do |reset|
      @vt.feed("\e[5 q#{reset}")
      assert_nil @grid.cursor_shape
    end
  end

  # Editors set a color and read it back to learn whether the terminal supports it.
  def test_status_request_reports_the_current_rendition
    @vt.feed("\e[1;4:3;38;5;9;48;2;1;2;3;58;5;4m\eP$qm\e\\")
    assert_equal "\eP1$r0;1;4:3;38:5:9;48:2::1:2:3;58:5:4m\e\\", @vt.replies.last
    @vt.feed("\e[m#{@vt.replies.last[/\d.*m/].then { |style| "\e[#{style.delete_prefix("1$r")}" }}x")
    assert_equal [9, [1, 2, 3]], [@grid[0, 0].foreground, @grid[0, 0].background]
    assert_equal({bold: true, underline: 3, underline_color: 4}, @grid[0, 0].attributes)
  end

  def test_horizontal_wheel_events_are_not_releases
    @vt.feed("\e[?1000h\e[?1006h")
    assert_equal ["\e[<66;1;1M", "\e[<67;1;1M"],
      %i[wheel_left wheel_right].map { |button| @vt.mouse(button: button, column: 0, row: 0) }
  end

  def test_command_markers_accept_options
    @vt.feed("\e]133;A;click_events=1\a$ \e]133;B\als\e]133;C;cmdline_url=ls\a\r\n\e]133;D;0\a")
    assert_equal ["ls"], @vt.commands.map(&:input)
  end
end
