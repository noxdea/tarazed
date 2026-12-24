# frozen_string_literal: true

require_relative "test_helper"

class ScreenBehaviorTest < Minitest::Test
  def screen(bytes, columns: 10, rows: 5, scrollback: 100)
    @grid = Tarazed::Grid.new(columns: columns, rows: rows, scrollback: scrollback)
    @vt = Tarazed::VT.new(@grid)
    @vt.feed(bytes)
    @grid
  end

  def cursor = [@grid.cursor_x, @grid.cursor_y]
  def history = @grid.scrollback.map { |row| row.map(&:text).join.rstrip }

  def test_shrinking_rows_keeps_the_prompt_near_the_top
    screen("$ ")
    @grid.resize(columns: 10, rows: 2)
    assert_equal ["$", ""], @grid.lines
    assert_equal [2, 0], cursor
    assert_empty history
  end

  def test_shrinking_rows_scrolls_only_what_the_cursor_needs
    screen("a\r\nb\r\nc\r\nd")
    @grid.resize(columns: 10, rows: 3)
    assert_equal %w[b c d], @grid.lines
    assert_equal ["a"], history
    assert_equal [1, 2], cursor
  end

  def test_resizing_uses_default_colors_for_new_cells
    screen("\e[41m")
    @grid.resize(columns: 12, rows: 6)
    assert_nil @grid[0, 11].background
    assert_nil @grid[5, 0].background
  end

  def test_widening_continues_after_a_full_line
    screen("1234567890")
    @grid.resize(columns: 12, rows: 5)
    @vt.feed("ab")
    assert_equal "1234567890ab", @grid.lines.first
  end

  def test_a_full_line_still_wraps_after_the_height_changes
    screen("1234567890")
    @grid.resize(columns: 10, rows: 6)
    @vt.feed("ab")
    assert_equal %w[1234567890 ab], @grid.lines.first(2)
  end

  def test_leaving_the_alternate_screen_restores_the_shell_cursor
    screen("main\e[?1049h\e[3;3H\e7\e8\e[?1049l")
    assert_equal [4, 0], cursor
  end

  def test_vertical_moves_stop_at_the_margins
    screen("\e[2;4r\e[3;1H\e[9A")
    assert_equal [0, 1], cursor
    @vt.feed("\e[9B")
    assert_equal [0, 3], cursor
    @vt.feed("\e[1;1H\e[9A\e[5;3H\e[9E")
    assert_equal [0, 4], cursor
  end

  def test_oversized_bottom_margin_is_clamped
    screen("\e[2;99r")
    assert_equal [1, 4], [@grid.scroll_top, @grid.scroll_bottom]
  end

  def test_lines_scrolled_above_a_fixed_footer_reach_the_scrollback
    screen("\e[5;1Hfooter\e[1;4r\e[4;1Ha\r\nb\r\nc\r\nd\r\ne")
    assert_equal ["b", "c", "d", "e", "footer"], @grid.lines
    assert_equal ["", "", "", "a"], history
  end

  def test_erasing_to_the_right_keeps_a_character_in_the_last_column
    screen("1234567890\e[Kx")
    assert_equal ["1234567890", "x"], @grid.lines.first(2)
  end

  def test_editing_cancels_a_pending_wrap
    { "\e[X" => "123456789x", "\e[@" => "123456789x", "\e[P" => "123456789x" }.each do |edit, line|
      assert_equal line, screen("1234567890#{edit}x").lines.first, edit.inspect
    end
  end

  def test_inserting_and_deleting_lines_return_to_the_line_start
    screen("one\r\ntwo\e[Lx")
    assert_equal ["one", "x", "two"], @grid.lines.first(3)
    @vt.feed("\e[1;3H\e[My")
    assert_equal ["y", "two"], @grid.lines.first(2)
  end

  def test_alignment_pattern_homes_the_cursor_and_resets_margins
    screen("\e[2;3r\e[3;4H")
    @grid.clear_damage
    @vt.feed("\e#8")
    assert_equal ["E" * 10] * 5, @grid.lines
    assert_equal [0, 0], cursor
    assert_equal [0, 4], [@grid.scroll_top, @grid.scroll_bottom]
    assert_equal 0..4, @grid.damage
  end

  def test_saved_cursor_includes_the_character_set
    screen("\e(0bcdehi")
    assert_equal "␉␌␍␊␤␋", @grid.lines.first
    screen("\e(0\e7\e(Bq\e8q")
    assert_equal "─", @grid.lines.first
    @vt.feed("\e[2;1H\e(B\e7\e(0\e8q")
    assert_equal "q", @grid.lines[1]
  end

  def test_combining_mark_joins_the_last_column_without_autowrap
    screen("\e[?7labcdefghie\u0301")
    assert_equal "abcdefghie\u0301", @grid.lines.first
  end

  def test_damage_covers_every_row_the_cursor_and_text_touch
    { "1234567890x" => [0, 1], "\n" => [0, 1], "\e[3;1H" => [0, 2] }.each do |bytes, rows|
      screen("")
      @grid.clear_damage
      @vt.feed(bytes)
      assert_equal rows, @grid.damage_rows, bytes.inspect
    end
    screen("\e7\e[4;1H")
    @grid.clear_damage
    @vt.feed("\e8")
    assert_equal [0, 3], @grid.damage_rows
  end

  def test_selection_keeps_spaces_at_a_soft_wrap
    screen("123456789 next")
    assert_equal "123456789 next", @grid.selection([0, 0], [10, 1])
    screen("123456789日本")
    assert_equal "123456789日本", @grid.selection([0, 0], [10, 1])
  end

  def test_erased_lines_stop_joining_the_next_one
    screen("1234567890wrapped\e[H\e[2Kone\r\n\e[2Ktwo")
    assert_equal "one\ntwo", @grid.selection([0, 0], [10, 1])
  end

  def test_link_columns_follow_cells
    screen("🇯🇵 https://a.example/日 x", columns: 40)
    assert_equal [{url: "https://a.example/日", column: 3, end_column: 23}], @grid.links(0)
  end

  def test_search_normalizes_the_query_like_the_text
    screen("caf\u00e9")
    assert_equal 1, @grid.search("cafe\u0301").length
  end

  def test_characters_wider_than_two_cells_keep_the_row_consistent
    screen("a\u2e3bbc")
    assert_equal [["a", 1], ["\u2e3b", 2], ["", 0], ["b", 1], ["c", 1]], @grid[0].first(5).map { |cell| [cell.text, cell.width] }
    @vt.feed("\e[1;2Hxyz")
    assert_equal "axyzc", @grid.lines.first
  end

  def test_cells_are_immutable_and_shared_with_the_scrollback
    screen("a\r\nb", rows: 1)
    before = @grid[0, 0]
    @vt.feed("\rc")
    assert_equal ["b", "c"], [before.text, @grid[0, 0].text]
    assert_raises(FrozenError) { before.text = "x" }
  end

  def test_combining_marks_per_cell_are_bounded
    screen("e" + "\u0301" * 5_000 + "x")
    assert_operator @grid[0, 0].text.bytesize, :<=, 258
    assert_equal "x", @grid[0, 1].text
  end
end
