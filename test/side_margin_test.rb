# frozen_string_literal: true

require_relative "test_helper"

class SideMarginTest < Minitest::Test
  def setup
    @grid = Tarazed::Grid.new(columns: 8, rows: 4)
    @vt = Tarazed::VT.new(@grid)
    @vt.feed("abcdefgh\r\nijklmnop\r\nqrstuvwx\r\nyz012345")
  end

  def test_scrolling_moves_only_the_columns_between_the_margins
    @vt.feed("\e[?69h\e[3;5s\e[S")
    assert_equal ["abklmfgh", "ijstunop", "qr012vwx", "yz   345"], @grid.lines
    assert_equal 0, @grid.scrollback.length
    @vt.feed("\e[2T")
    assert_equal ["ab   fgh", "ij   nop", "qrklmvwx", "yzstu345"], @grid.lines
  end

  def test_lines_and_characters_are_inserted_and_deleted_between_the_margins
    @vt.feed("\e[?69h\e[3;5s\e[2;4H\e[L")
    assert_equal ["abcdefgh", "ij   nop", "qrklmvwx", "yzstu345"], @grid.lines
    assert_equal [2, 1], [@grid.cursor_x, @grid.cursor_y]
    @vt.feed("\e[M\e[1;3H\e[@")
    assert_equal ["ab cdfgh", "ijklmnop", "qrstuvwx", "yz   345"], @grid.lines
    @vt.feed("\e[P\e[1;1H\e[P\e[L")
    assert_equal ["abcd fgh", "ijklmnop", "qrstuvwx", "yz   345"], @grid.lines, "nothing changes outside"
  end

  def test_columns_are_inserted_and_deleted
    @vt.feed("\e[2;3r\e[2;3H\e['}")
    assert_equal ["abcdefgh", "ij klmno", "qr stuvw", "yz012345"], @grid.lines
    @vt.feed("\e[2'~")
    assert_equal ["abcdefgh", "ijlmno", "qrtuvw", "yz012345"], @grid.lines
  end

  def test_text_wraps_between_the_margins_and_does_not_join_rows
    @vt.feed("\e[2J\e[?69h\e[3;5s\e[1;3H12345あい")
    assert_equal ["  123", "  45", "  あ", "  い"], @grid.lines
    @vt.resize(columns: 12, rows: 4)
    assert_equal ["  123", "  45", "  あ", "  い"], @grid.lines
  end

  def test_the_cursor_stops_at_the_margins
    @vt.feed("\e[?69h\e[3;5s\e[1;4H\e[9C")
    assert_equal 4, @grid.cursor_x
    @vt.feed("\e[9D")
    assert_equal 2, @grid.cursor_x
    @vt.feed("\e[1;7H\e[9C")
    assert_equal 7, @grid.cursor_x
    @vt.feed("\r")
    assert_equal 2, @grid.cursor_x
    @vt.feed("\e[?6h\e[2;2H\e[6n")
    assert_equal [3, 1], [@grid.cursor_x, @grid.cursor_y]
    assert_equal "\e[2;2R", @vt.replies.last
  end

  def test_wide_characters_on_a_margin_are_cleared
    @vt.feed("\e[2J\e[1;1Haあbいc\r\ndうeえf\e[?69h\e[3;5s\e[S")
    assert_equal ["a  e  c", "d     f"], @grid.lines.first(2)
    @vt.feed("\e[?69l\e[1;1Hあいうえ\e[?69h\e[2;5s\e[1;3H\e[P")
    assert_equal "あ    え", @grid.lines.first
    @grid.cells.each do |row|
      row.each_with_index { |cell, column| assert_equal 2, row[column - 1].width if cell.width.zero? }
      row.each_with_index { |cell, column| assert_equal 0, row[column + 1].width if cell.width == 2 }
      assert_equal 8, row.length
    end
  end

  def test_the_mode_decides_what_the_sequence_means
    @vt.feed("\e[2;3H\e[s\e[1;1H\e[u")
    assert_equal [2, 1], [@grid.cursor_x, @grid.cursor_y]
    assert_equal [0, 7], [@grid.scroll_left, @grid.scroll_right]
    @vt.feed("\e[?69$p\e[?69h\e[3;5s\e[?69$p\eP$qs\e\\\e[?69l")
    assert_equal ["\e[?69;2$y", "\e[?69;1$y", "\eP1$r3;5s\e\\"], @vt.replies
    assert_equal [0, 7], [@grid.scroll_left, @grid.scroll_right]
  end

  def test_rows_that_were_moved_apart_are_no_longer_one_line
    grid = Tarazed::Grid.new(columns: 6, rows: 4)
    vt = Tarazed::VT.new(grid)
    vt.feed("ab\r\n01234567\e[?69h\e[3;4s\e[1;3H\e[M\e[?69l")
    lines = grid.lines
    vt.resize(columns: 12, rows: 4)
    assert_equal lines, grid.lines

    vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 6, rows: 4))
    vt.feed("0123456789abcdefgh\e[?69h\e[3;4s\e[S\e[?69l")
    lines = vt.grid.lines
    vt.resize(columns: 12, rows: 4)
    assert_equal lines, vt.grid.lines
  end
end
