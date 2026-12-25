# frozen_string_literal: true

require_relative "test_helper"

class UnicodeTest < Minitest::Test
  # A run of characters is printed at once, so it has to give what single characters give.
  def test_runs_of_characters_equal_single_ones
    texts = ["日本語のとても長い行、한글┌──┐éàЖ", "\u1100한글", "\u0600漢字", "a\u3099がガ", "👩\u200d漢👩\u200d💻字", "\e[4h漢字\e[4l仮名", "\e[?7l日本語仮名éé"]
    texts.product([1, 2, 3, 7, 10]).each do |text, columns|
      whole, single = Array.new(2) { Tarazed::Grid.new(columns: columns, rows: 4) }
      Tarazed::VT.new(whole).feed("xyz\e[H\e[31m#{text}")
      Tarazed::VT.new(single).tap { |vt| "xyz\e[H\e[31m#{text}".each_char { |char| vt.feed(char) } }

      state = ->(grid) { [grid.scrollback.to_a + grid.cells, grid.cursor_x, grid.cursor_y, grid.wrap_pending?, grid.damage_rows] }
      assert_equal state.call(single), state.call(whole), "#{text.inspect} in #{columns} columns"
    end
  end

  def test_split_utf8_graphemes_keep_cursor_and_continuation_cells
    grid = Tarazed::Grid.new(columns: 30, rows: 2)
    terminal = Tarazed::VT.new(grid)
    text = "🇯🇵👩🏽‍💻1️⃣e\u0301A"
    text.bytes.each { |byte| terminal.feed(byte.chr) }
    assert_equal 8, grid.cursor_x
    assert_equal text, grid.lines.first
    assert_equal [2, 0, 2, 0, 2, 0, 1, 1], grid.cells.first.first(8).map(&:width)
  end

  def test_emoji_presentation_growth_at_right_margin_wraps_as_one_cluster
    grid = Tarazed::Grid.new(columns: 3, rows: 2)
    terminal = Tarazed::VT.new(grid)
    terminal.feed("ab❤\ufe0fx")
    assert_equal "ab", grid.lines.first
    assert_equal "❤️x", grid.lines.last
  end
end
