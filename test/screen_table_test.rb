# frozen_string_literal: true

require_relative "test_helper"

# What a sequence does to a full screen: the rows it changes, and where it leaves the cursor.
class ScreenTableTest < Minitest::Test
  DIGITS, LOWER, UPPER, LAST = ROWS = %w[0123456789 abcdefghij ABCDEFGHIJ KLMNOPQRST].freeze
  EMPTY = {0 => "", 1 => "", 2 => "", 3 => ""}.freeze
  UP = {0 => LOWER, 1 => UPPER, 2 => LAST, 3 => ""}.freeze
  DOWN = {0 => "", 1 => DIGITS, 2 => LOWER, 3 => UPPER}.freeze

  # Every sequence starts here, in the third column of the second row.
  START = "\e[2;3H"

  def setup
    @vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 10, rows: 4))
    @grid = @vt.grid
  end

  def check(cases, before = "")
    cases.each do |bytes, (changes, cursor)|
      setup
      @vt.feed("#{ROWS.join("\r\n")}#{before}#{START}")
      previous = @grid.cells.map(&:dup)
      @grid.clear_damage
      @vt.feed(bytes)

      name = bytes.inspect
      assert_equal ROWS.each_with_index.map { |row, index| changes.fetch(index, row) }, @grid.lines, name
      assert_equal cursor, [@grid.cursor_x, @grid.cursor_y], name
      assert(@grid.cells.all? { |row| row.length == 10 }, name)
      changed = @grid.cells.each_index.reject { |index| @grid.cells[index] == previous[index] }
      assert_empty changed - @grid.damage_rows, name
      assert_empty @grid.damage_rows - [0, 1, 2, 3], name
    end
  end

  def test_the_cursor_moves
    check("\e[A" => [{}, [2, 0]], "\e[5A" => [{}, [2, 0]], "\e[2B" => [{}, [2, 3]], "\e[9B" => [{}, [2, 3]], "\e[2C" => [{}, [4, 1]], "\e[99C" => [{}, [9, 1]],
      "\e[D" => [{}, [1, 1]], "\e[9D" => [{}, [0, 1]], "\e[E" => [{}, [0, 2]], "\e[2E" => [{}, [0, 3]], "\e[F" => [{}, [0, 0]], "\e[7G" => [{}, [6, 1]], "\e[`" => [{}, [0, 1]],
      "\e[H" => [{}, [0, 0]], "\e[0;0H" => [{}, [0, 0]], "\e[3H" => [{}, [0, 2]], "\e[;4H" => [{}, [3, 0]], "\e[4;2f" => [{}, [1, 3]], "\e[99;99H" => [{}, [9, 3]],
      "\e[4d" => [{}, [2, 3]], "\e[d" => [{}, [2, 0]], "\e[e" => [{}, [2, 2]], "\e[2a" => [{}, [4, 1]], "\b" => [{}, [1, 1]], "\b\b\b" => [{}, [0, 1]], "\r" => [{}, [0, 1]],
      "\n" => [{}, [2, 2]], "\v" => [{}, [2, 2]], "\f" => [{}, [2, 2]], "\e[20h\n" => [{}, [0, 2]], "\eD" => [{}, [2, 2]], "\eE" => [{}, [0, 2]], "\eM" => [{}, [2, 0]],
      "\e6" => [{}, [1, 1]], "\e9" => [{}, [3, 1]], "\x7f\0" => [{}, [2, 1]])
  end

  def test_the_cursor_returns_to_where_it_was_saved
    check("\e7\e[H\e8" => [{}, [2, 1]], "\e[s\e[H\e[u" => [{}, [2, 1]], "\e[?1048h\e[H\e[?1048l" => [{}, [2, 1]], "\e8" => [{}, [0, 0]], "\e7\e[H\e[!p\e8" => [{}, [0, 0]],
      "\e[2;10Hx\e7\e[H\e8y" => [{1 => "abcdefghix", 2 => "yBCDEFGHIJ"}, [1, 2]])
    check({"\e[?6h\e[2;2H\e7\e[?6l\e8\e[H" => [{}, [0, 1]]}, "\e[2;3r")
  end

  def test_tabulators
    check("\t" => [{}, [8, 1]], "\t\t" => [{}, [9, 1]], "\e[2I" => [{}, [9, 1]], "\e[Z" => [{}, [0, 1]], "\e[1;10H\e[Z" => [{}, [8, 0]], "\e[1;9H\e[Z" => [{}, [0, 0]],
      "\e[1;10H\e[2Z" => [{}, [0, 0]], "\eH\e[H\t" => [{}, [2, 0]], "\eH\t" => [{}, [8, 1]], "\eH\e[Z" => [{}, [0, 1]], "\eH\e[g\e[H\t" => [{}, [8, 0]], "\e[3g\e[H\t" => [{}, [9, 0]],
      "\e[1;5H\eH\e[1;3H\eH\e[H\t\t" => [{}, [4, 0]], "\e[2;10Hj\tx" => [{2 => "xBCDEFGHIJ"}, [1, 2]])
  end

  def test_text_is_erased
    ["", "?"].each do |prefix|
      check("\e[#{prefix}J" => [{1 => "ab", 2 => "", 3 => ""}, [2, 1]], "\e[#{prefix}1J" => [{0 => "", 1 => "   defghij"}, [2, 1]], "\e[#{prefix}2J" => [EMPTY, [2, 1]],
        "\e[#{prefix}9J" => [{}, [2, 1]], "\e[#{prefix}K" => [{1 => "ab"}, [2, 1]], "\e[#{prefix}1K" => [{1 => "   defghij"}, [2, 1]], "\e[#{prefix}2K" => [{1 => ""}, [2, 1]],
        "\e[#{prefix}9K" => [{}, [2, 1]], "\e[2;10H\e[#{prefix}K" => [{1 => "abcdefghi"}, [9, 1]])
    end
    check("\e[X" => [{1 => "ab defghij"}, [2, 1]], "\e[3X" => [{1 => "ab   fghij"}, [2, 1]], "\e[99X" => [{1 => "ab"}, [2, 1]])
  end

  def test_characters_and_lines_are_inserted_and_deleted
    check("\e[2@" => [{1 => "ab  cdefgh"}, [2, 1]], "\e[99@" => [{1 => "ab"}, [2, 1]], "\e[2P" => [{1 => "abefghij"}, [2, 1]], "\e[99P" => [{1 => "ab"}, [2, 1]],
      "\e[4hXY\e[4lZ" => [{1 => "abXYZdefgh"}, [5, 1]], "\e[L" => [{1 => "", 2 => LOWER, 3 => UPPER}, [0, 1]], "\e[2L" => [{1 => "", 2 => "", 3 => LOWER}, [0, 1]],
      "\e[3L" => [{1 => "", 2 => "", 3 => ""}, [0, 1]], "\e[99L" => [{1 => "", 2 => "", 3 => ""}, [0, 1]], "\e[M" => [{1 => UPPER, 2 => LAST, 3 => ""}, [0, 1]],
      "\e[2M" => [{1 => LAST, 2 => "", 3 => ""}, [0, 1]], "\e[99M" => [{1 => "", 2 => "", 3 => ""}, [0, 1]],
      "\e[2'}" => [{0 => "01  234567", 1 => "ab  cdefgh", 2 => "AB  CDEFGH", 3 => "KL  MNOPQR"}, [2, 1]], "\e['~" => [{0 => "013456789", 1 => "abdefghij", 2 => "ABDEFGHIJ", 3 => "KLNOPQRST"}, [2, 1]],
      "\e[2;1H\e6" => [{0 => " 012345678", 1 => " abcdefghi", 2 => " ABCDEFGHI", 3 => " KLMNOPQRS"}, [0, 1]], "\e[2;10H\e9" => [{0 => "123456789", 1 => "bcdefghij", 2 => "BCDEFGHIJ", 3 => "LMNOPQRST"}, [9, 1]])
  end

  def test_the_screen_scrolls
    check("\e[S" => [UP, [2, 1]], "\e[2S" => [{0 => UPPER, 1 => LAST, 2 => "", 3 => ""}, [2, 1]], "\e[99S" => [EMPTY, [2, 1]], "\e[T" => [DOWN, [2, 1]],
      "\e[2T" => [{0 => "", 1 => "", 2 => DIGITS, 3 => LOWER}, [2, 1]], "\e[99T" => [EMPTY, [2, 1]], "\e[1;2;3;4;5T" => [{}, [2, 1]], "\e[4;3H\n" => [UP, [2, 3]],
      "\e[4;3H\eD" => [UP, [2, 3]], "\e[4;3H\eE" => [UP, [0, 3]], "\e[1;3H\eM" => [DOWN, [2, 0]], "\e[4;9Hxyz" => [{0 => LOWER, 1 => UPPER, 2 => "KLMNOPQRxy", 3 => "z"}, [1, 3]])
    assert_equal [DIGITS], @grid.scrollback.map { |row| row.map(&:text).join }
  end

  def test_scrolling_stays_in_its_region
    check({"\e[S" => [{1 => UPPER, 2 => ""}, [2, 1]], "\e[9S" => [{1 => "", 2 => ""}, [2, 1]], "\e[T" => [{1 => "", 2 => LOWER}, [2, 1]], "\e[9T" => [{1 => "", 2 => ""}, [2, 1]],
      "\e[L" => [{1 => "", 2 => LOWER}, [0, 1]], "\e[9L" => [{1 => "", 2 => ""}, [0, 1]], "\e[M" => [{1 => UPPER, 2 => ""}, [0, 1]], "\e[9M" => [{1 => "", 2 => ""}, [0, 1]],
      "\e[3;3H\n" => [{1 => UPPER, 2 => ""}, [2, 2]], "\e[4;3H\n" => [{}, [2, 3]], "\eM" => [{1 => "", 2 => LOWER}, [2, 1]], "\e[1;3H\eM" => [{}, [2, 0]], "\e[3;3H\eM" => [{}, [2, 1]],
      "\e[4;3H\e[L" => [{}, [2, 3]], "\e[4;3H\e[M" => [{}, [2, 3]], "\e[1;3H\e[M" => [{}, [2, 0]], "\e[4;3H\e['}" => [{}, [2, 3]], "\e[4;3H\e['~" => [{}, [2, 3]],
      "\e[4;10H\e9" => [{}, [9, 3]], "\e[2;10H\e9" => [{1 => "bcdefghij", 2 => "BCDEFGHIJ"}, [9, 1]],
      "\e[9A" => [{}, [2, 1]], "\e[3;3H\e[9A" => [{}, [2, 1]], "\e[9B" => [{}, [2, 2]], "\e[1;1H\e[9A" => [{}, [0, 0]], "\e[4;1H\e[9A" => [{}, [0, 1]], "\e[4;1H\e[9B" => [{}, [0, 3]], "\e[H\e[9B" => [{}, [0, 2]],
      "\e[?6h" => [{}, [0, 1]], "\e[?6h\e[2;4H" => [{}, [3, 2]], "\e[?6h\e[9;4H" => [{}, [3, 2]], "\e[?6h\e[2d" => [{}, [0, 2]], "\e[?6h\e[9A" => [{}, [0, 1]], "\e[?6h\e[?6l" => [{}, [0, 0]],
      "\e[r" => [{}, [0, 0]], "\e[r\e[S" => [UP, [0, 0]], "\e[3;2r\e[S" => [{1 => UPPER, 2 => ""}, [2, 1]], "\e[3;3r\e[S" => [{1 => UPPER, 2 => ""}, [2, 1]], "\e[;2r\e[S" => [{0 => LOWER, 1 => ""}, [0, 0]]}, "\e[2;3r")
    check({"\e[S" => [{1 => UPPER, 2 => ""}, [2, 1]]}, "\e[2;3r")
    assert_equal 0, @grid.scrollback.length
  end

  def test_text_wraps_at_the_right_edge
    check("\e[2;9Hxyz" => [{1 => "abcdefghxy", 2 => "zBCDEFGHIJ"}, [1, 2]], "\e[2;9Hxy" => [{1 => "abcdefghxy"}, [9, 1]], "\e[?7l\e[2;9Hxyz" => [{1 => "abcdefghxz"}, [9, 1]],
      "\e[2;10Hx\by" => [{1 => "abcdefghyx"}, [9, 1]], "\e[2;10Hx\ry" => [{1 => "ybcdefghix"}, [1, 1]], "\e[2;10Hx\ny" => [{1 => "abcdefghix", 2 => "ABCDEFGHIy"}, [9, 2]],
      "\e[2;10Hx\eMy" => [{0 => "012345678y", 1 => "abcdefghix"}, [9, 0]], "\e[2;10Hx\e[Ky" => [{1 => "abcdefghix", 2 => "yBCDEFGHIJ"}, [1, 2]], "\e[4;10Hx\e#8y" => [{0 => "yEEEEEEEEE", 1 => "E" * 10, 2 => "E" * 10, 3 => "E" * 10}, [1, 0]],
      "\e[2;10H\u3042" => [{2 => "\u3042CDEFGHIJ"}, [2, 2]], "\e[2;9H\u3042x" => [{1 => "abcdefgh\u3042", 2 => "xBCDEFGHIJ"}, [1, 2]],
      "\e[?7l\e[2;10H\u3042" => [{}, [9, 1]], "\e[?7l\e[2;9H\u3042\u3044" => [{1 => "abcdefgh\u3042"}, [9, 1]])
  end

  def test_the_last_character_is_repeated
    check("x\e[3b" => [{1 => "abxxxxghij"}, [6, 1]], "xy\e[b" => [{1 => "abxyyfghij"}, [5, 1]], "\u3042\e[b" => [{1 => "ab\u3042\u3042ghij"}, [6, 1]], "\u00e9\u00e8\e[b" => [{1 => "ab\u00e9\u00e8\u00e8fghij"}, [5, 1]],
      "\u{1f600}\e[b" => [{1 => "ab\u{1f600}\u{1f600}ghij"}, [6, 1]], "\e(0q\e[b" => [{1 => "ab\u2500\u2500efghij"}, [4, 1]])
    setup
    @vt.feed("\e[3b")
    assert_equal "", @grid.lines.first
  end

  def test_the_other_screen
    check("\e[?1049h" => [EMPTY, [0, 0]], "\e[?47h" => [EMPTY, [0, 0]], "\e[?1047h" => [EMPTY, [0, 0]], "\e[?1049hx\e[?1049hy" => [EMPTY.merge(0 => "xy"), [2, 0]], "\e[?1049hx\e[?1049l" => [{}, [2, 1]],
      "\e[?1049l" => [{}, [2, 1]], "\e[?47l" => [{}, [2, 1]], "\e[2;10Hj\e[?47hx" => [EMPTY.merge(0 => "x"), [1, 0]],
      "\e[2;3r\e[?47h\e[4;1Hx\n" => [EMPTY.merge(2 => "x"), [1, 3]], "\e[?47h\e[2;3r\e[?47l\e[4;1H\n" => [UP, [0, 3]])
  end

  def test_control_bytes_of_eight_bits
    check("\x84".b => [{}, [2, 2]], "\x85".b => [{}, [0, 2]], "\x8d".b => [{}, [2, 0]], "\x9b2K".b => [{1 => ""}, [2, 1]], "\x80\x83\x86\x8c\x8e\x8f\x91\x9a\x9c\x9f".b => [{}, [2, 1]],
      "\x9d2;t\x9cx".b => [{1 => "abxdefghij"}, [3, 1]], "\x90ab\x9cx".b => [{1 => "abxdefghij"}, [3, 1]])
  end

  def test_broken_sequences_end_where_they_should
    check("\e[2\x18Kx" => [{1 => "abKxefghij"}, [4, 1]], "\e[2\x1aKx" => [{1 => "abKxefghij"}, [4, 1]], "\e\x18cx" => [{1 => "abcxefghij"}, [4, 1]], "\e[2\x19K" => [{1 => ""}, [2, 1]], "\e[2\x17K" => [{1 => ""}, [2, 1]],
      "\e[9;9\e[2K" => [{1 => ""}, [2, 1]], "\e[\b2K" => [{1 => ""}, [1, 1]], "\e[\x7f2K" => [{1 => ""}, [2, 1]], "\e[1<Kx" => [{1 => "abxdefghij"}, [3, 1]], "\e[2 Kx" => [{1 => "abxdefghij"}, [3, 1]],
      "\e[#{"0" * 500}2K" => [{1 => ""}, [2, 1]],
      "\e]2;t\x18x" => [{1 => "abxdefghij"}, [3, 1]], "\e]2;t\x1ax" => [{1 => "abxdefghij"}, [3, 1]], "\e_x\ay\e\\z" => [{1 => "abzdefghij"}, [3, 1]], "\e^x\e\\z" => [{1 => "abzdefghij"}, [3, 1]], "\eXx\e\\z" => [{1 => "abzdefghij"}, [3, 1]],
      "\ePx\ay\e\\z" => [{1 => "abzdefghij"}, [3, 1]], "\e]2;t\e[2K" => [{1 => ""}, [2, 1]], "\e%Gx" => [{1 => "abxdefghij"}, [3, 1]], "\e#{" " * 40}8x" => [{1 => "abxdefghij"}, [3, 1]], "\e#3x" => [{1 => "abxdefghij"}, [3, 1]])
  end

  def test_character_sets
    check("\e(0q\e(Bq" => [{1 => "ab\u2500qefghij"}, [4, 1]], "\e)0q\x0eq\x0fq" => [{1 => "abq\u2500qfghij"}, [5, 1]], "\e(0\x0eq" => [{1 => "abqdefghij"}, [3, 1]], "\e(0\e(Aq" => [{1 => "abqdefghij"}, [3, 1]],
      "\e)0\x0e\ecq" => [EMPTY.merge(0 => "q"), [1, 0]], "\e)0\x0e\e[!pq" => [{1 => "abqdefghij"}, [3, 1]], "\e(0A~\u00e9" => [{1 => "abA\u00b7\u00e9fghij"}, [5, 1]])
  end

  def test_side_margins
    check({"\e[2;4Hxyzw" => [{1 => "abcxyzghij", 2 => "ABwDEFGHIJ"}, [3, 2]], "\e[2;1H1234567" => [{1 => "123456ghij", 2 => "AB7DEFGHIJ"}, [3, 2]],
      "\e[2;5H\r" => [{}, [2, 1]], "\e[2;3H\r" => [{}, [2, 1]], "\e[2;2H\r" => [{}, [0, 1]], "\e[4;9H\n" => [{}, [8, 3]], "\e[4;1H\n" => [{}, [0, 3]], "\e[1;9H\eM" => [{}, [8, 0]],
      "\e[4;4H\n" => [{0 => "01cdef6789", 1 => "abCDEFghij", 2 => "ABMNOPGHIJ", 3 => "KL    QRST"}, [3, 3]], "\e[1;4H\eM" => [{0 => "01    6789", 1 => "ab2345ghij", 2 => "ABcdefGHIJ", 3 => "KLCDEFQRST"}, [3, 0]],
      "\e[2;1H\e[9D" => [{}, [0, 1]], "\e[2;1H\e[9C" => [{}, [5, 1]], "\e[2;3H\e[9D" => [{}, [2, 1]], "\e[2;8H\e[9D" => [{}, [2, 1]], "\e[2;8H\e[9C" => [{}, [9, 1]], "\e[2;2H\b\b" => [{}, [0, 1]],
      "\e[2;3H\t" => [{}, [5, 1]], "\e[2;7H\t" => [{}, [8, 1]], "\e[2;3H\e[6;3s" => [{}, [2, 1]], "\e[2;3H\e[3;3s" => [{}, [2, 1]], "\e[5;99s\e[2;5H\e[@" => [{1 => "abcd efghi"}, [4, 1]], "\e[2;3H\e[s" => [{}, [0, 0]],
      "\e[?6h\e[1;2H" => [{}, [3, 0]], "\e[?6h\e[1;99H" => [{}, [5, 0]], "\e[?6h\e[2G" => [{}, [3, 0]], "\e[2;9H\e[@" => [{}, [8, 1]], "\e[2;1H\e[P" => [{}, [0, 1]], "\e[2;9H\e[L" => [{}, [8, 1]], "\e[2;1H\e[M" => [{}, [0, 1]],
      "\e[2;4H\e[9@" => [{1 => "abc   ghij"}, [3, 1]], "\e[2;4H\e[9P" => [{1 => "abc   ghij"}, [3, 1]], "\e[3;4H\e[9M" => [{2 => "AB    GHIJ", 3 => "KL    QRST"}, [2, 2]], "\e[2;3H\e6" => [{0 => "01 2346789", 1 => "ab cdeghij", 2 => "AB CDEGHIJ", 3 => "KL MNOQRST"}, [2, 1]],
      "\e[2;6H\e9" => [{0 => "01345 6789", 1 => "abdef ghij", 2 => "ABDEF GHIJ", 3 => "KLNOP QRST"}, [5, 1]], "\e[2;6H\u3042" => [{2 => "AB\u3042EFGHIJ"}, [4, 2]], "\e[?69l\e[4;9H\n" => [UP, [8, 3]], "\ec\e[4;9H\n" => [EMPTY, [8, 3]]}, "\e[?69h\e[3;6s")
  end
end
