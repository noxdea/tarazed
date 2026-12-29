# frozen_string_literal: true

require_relative "test_helper"

class ScreenStateTest < Minitest::Test
  WIDE = "あいうえお"

  def terminal(bytes = "", columns: 10, rows: 3, scrollback: 100)
    @grid = Tarazed::Grid.new(columns: columns, rows: rows, scrollback: scrollback)
    @vt = Tarazed::VT.new(@grid)
    @vt.feed(bytes)
    @grid
  end

  def cursor = [@grid.cursor_x, @grid.cursor_y]
  def history = @grid.scrollback.map { |row| row.map(&:text).join.rstrip }

  def assert_whole_characters(name = nil)
    @grid.cells.each do |row|
      assert_equal @grid.columns, row.length, name
      row.each_with_index do |cell, column|
        assert_equal 2, row[column - 1].width, name if cell.width.zero?
        assert_equal 0, row.fetch(column + 1).width, name if cell.width == 2
      end
    end
  end

  # Every change that starts or ends in the middle of a wide character removes both halves.
  def test_wide_characters_are_never_cut
    {"\e[1;2Hx" => " xいうえお", "\e[1;3Hx" => "あx うえお", "\e[1;2Hxyz" => " xyzうえお", "\e[1;2Hxy" => " xy うえお", "\e[1;2Hか" => " か うえお", "\e[1;3Hか" => "あかうえお",
     "\e[1;2Hかき" => " かき えお", "\e[1;10Hx" => "あいうえ x", "\e[1;9Hx" => "あいうえx", "\e[1;2H\e[X" => "  いうえお", "\e[1;1H\e[X" => "  いうえお", "\e[1;2H\e[3X" => "    うえお",
     "\e[1;2H\e[2X" => "    うえお", "\e[1;2H\e[K" => "", "\e[1;4H\e[K" => "あ", "\e[1;4H\e[1K" => "    うえお", "\e[1;3H\e[1K" => "    うえお", "\e[1;2H\e[@" => "   いうえ", "\e[1;3H\e[@" => "あ いうえ",
     "\e[1;2H\e[P" => " いうえお", "\e[1;3H\e[P" => "あ うえお", "\e[1;2H\e[2P" => "  うえお", "\e[4h\e[1;3Hか" => "あかいうえ", "\e[4h\e[1;2Hx" => " x いうえ", "\e[?69h\e[2;5s\e[1;3Hか" => "あかうえお",
     "\e[?69h\e[2;6s\e[1;2H\e[P" => " いう えお", "\e[?69h\e[3;5s\e[1;3H\e[@" => "あ い えお", "\e[?69h\e[3;5s\e[1;3H\e[S" => "あ    えお", "\e[?69h\e[3;6s\e[1;5H\e[P" => "あい  えお", "\e[?69h\e[3;6s\e[2S" => "あ    えお",
     "\e[?69h\e[3;6s\e[T\e[S" => "あいうえお", "\e[?69h\e[3;6s\e[2;1H\e[T\e[1;3H\e[M" => "あいうえお", "\e[1;3H\e['}" => "あ いうえ", "\e[1;1H\e6" => " あいうえ", "\e[?69h\e[1;5s\e[1;1H\e[@" => " あい えお"}.each do |bytes, line|
      terminal("#{WIDE}#{bytes}")
      assert_equal line.sub(/ +\z/, ""), @grid.lines.first, bytes.inspect
      assert_whole_characters(bytes.inspect)
    end
  end

  def test_a_wide_character_needs_two_columns
    {1 => "x", 2 => "あ", 3 => "aあ"}.each do |columns, text|
      terminal(text, columns: columns, rows: 2)
      assert_equal [text, ""], @grid.lines
      assert_equal [columns - 1, 0, true], [*cursor, @grid.wrap_pending?]
      assert_whole_characters
    end
    terminal("aあ", columns: 2, rows: 2)
    assert_equal ["a", "あ"], @grid.lines
  end

  # A character can grow after its cell was drawn, when the next one joins it.
  def test_joined_characters_take_their_width
    {"❤\ufe0fx" => ["❤\ufe0fx", [2, 0, 1]], "a❤\ufe0fx" => ["a❤\ufe0fx", [1, 2, 0, 1]], "あ\u3099x" => ["あ\u3099x", [2, 0, 1]], "e\u0301\u0302x" => ["e\u0301\u0302x", [1, 1]],
     "❤い\e[1;2H\ufe0f" => ["❤\ufe0f", [2, 0, 1]], "\u0301x" => ["x", [1]]}.each do |text, (line, widths)|
      terminal(text)
      assert_equal line, @grid.lines.first, text.inspect
      assert_equal widths, @grid[0].first(widths.length).map(&:width), text.inspect
      assert_whole_characters
    end
    terminal("\e[31ma❤\e[32m\ufe0f")
    assert_equal [1, 1], @grid[0][1, 2].map(&:foreground)
  end

  def test_a_character_that_grows_at_the_edge
    terminal("12345678❤\ufe0fx")
    assert_equal ["12345678❤\ufe0f", "x"], @grid.lines.first(2)
    terminal("123456789❤\ufe0f")
    assert_equal ["123456789", "❤\ufe0f", 2, 1], [*@grid.lines.first(2), *cursor]
    assert_equal "123456789❤\ufe0f", @grid.selection([0, 0], [10, 1])
    terminal("\e[?7l123456789❤\ufe0f")
    assert_equal ["123456789❤\ufe0f", 1, 9, 0], [@grid.lines.first, @grid[0, 9].width, *cursor]
    terminal("❤\ufe0f", columns: 1)
    assert_equal ["❤\ufe0f", 1], [@grid.lines.first, @grid[0, 0].width]
  end

  def test_erased_cells_keep_only_the_background
    colors = ->(row, column) { @grid[row, column].then { |cell| [cell.text, cell.width, cell.foreground, cell.background, cell.attributes, cell.hyperlink] } }
    {"\e[K" => [0, 9], "\e[2J" => [2, 9], "\e[X" => [0, 1], "\e[@" => [0, 1], "\e[P" => [0, 9], "\e[S" => [2, 0], "\e[L" => [0, 0], "\e['}" => [2, 1]}.each do |bytes, (row, column)|
      terminal("#{(["x" * 10] * 3).join("\r\n")}\e[1;2H\e[1;4;31;44m\e]8;;https://a.example\a#{bytes}")
      assert_equal [" ", 1, 1, 4, {}, nil], colors.call(row, column), bytes.inspect
    end
    terminal("\e[1;31;44m\e#8")
    assert_equal ["E", 1, 1, 4, {}, nil], colors.call(2, 9)
  end

  # Programs write in any pieces, and characters printed together equal single ones.
  def test_output_can_be_split_anywhere
    pieces = ["ab", "漢字", "é", "e\u0301", "❤\ufe0f", "🇯🇵", "\r", "\n", "\t", "\b", "\e[31m", "\e[1;4:3m", "\e[m", "\e[H", "\e[2;5H", "\e[2K", "\e[3P", "\e[2@", "\e[L", "\e[M", "\eM", "\e[S",
      "\e[2;3r", "\e[r", "\e7", "\e8", "\e(0q\e(B", "\e[?7l", "\e[?7h", "\e[4h", "\e[4l", "\e]2;題名\a", "\e]8;;https://a.example\e\\", "\e]8;;\a", "\e[6n", "\e[2b", "0123456789012", "\e[?1049h", "\e[?1049l", "\eP$qm\e\\"]
    random = Random.new(1)
    300.times do
      text = Array.new(12) { pieces.sample(random: random) }.join
      states = [[text], text.chars, text.b.chars].map do |parts|
        terminal(columns: 8)
        parts.each { |part| @vt.feed(part) }
        assert_whole_characters(text.inspect)
        [@grid.cells, @grid.scrollback.to_a, cursor, @grid.wrap_pending?, @grid.damage_rows, @vt.replies, @vt.title, @grid.foreground]
      end
      assert_equal states[0], states[1], text.inspect
      assert_equal states[0], states[2], text.inspect
    end
  end

  # Without a scrollback, a long text skips the rows that would scroll away.
  def test_long_text_without_a_scrollback
    [5, 29, 30, 31, 40, 45, 60, 1_005].each do |length|
      ["", "\e[H", "\e[1;2H", "\e[31m", "x\e[H", "\e[?7l", "\e[44m\e[J\e[m", "\e[4m   \e[m\e[H", "\e[?69h\e[2;5s", "\e[?1049h", "\e[2;3r"].each do |before|
        text = Array.new(length) { |index| (48 + index % 70).chr }.join
        states = [0, 1_000].map do |scrollback|
          terminal(before + text, scrollback: scrollback)
          [@grid.lines, cursor, @grid.wrap_pending?, @grid.history_row, @grid.cells, @grid.damage_rows]
        end
        assert_equal states[1], states[0], [length, before].inspect
      end
    end
  end

  def test_resets
    dirty = "\e[1;31;44m\e]8;;https://a.example\a\e[5 q\e[?25l\e[?7l\e[4h\e[2;3r\e[?6h\e[?69h\e[2;5s\e[3g\e[2;2Htext"
    state = -> { [@grid.foreground, @grid.background, @grid.attributes, @grid.hyperlink, @grid.cursor_visible, @grid.autowrap, @grid.insert_mode, @grid.origin_mode, @grid.cursor_shape, @grid.cursor_blink] }
    defaults = [nil, nil, {}, nil, true, true, false, false, nil, nil]

    terminal(dirty)
    refute_equal defaults, state.call
    @grid.clear_damage
    @vt.feed("\e[!p")
    assert_equal defaults, state.call
    assert_equal [[2], 4, 2], [@grid.damage_rows, *cursor]
    assert_equal ["", "", "  tet"], @grid.lines

    terminal("#{dirty}\e7\e[?2026h\e[?1049h")
    @grid.clear_damage
    @vt.feed("\ec")
    assert_equal defaults, state.call
    assert_equal [false, false, [0, 1, 2], 0, 0, ["", "", ""]], [@grid.alternate?, @grid.synchronized?, @grid.damage_rows, *cursor, @grid.lines]
    @vt.feed("ab\tc\e8d")
    assert_equal "db      c", @grid.lines.first
  end

  def test_the_cursor_stays_on_a_smaller_screen
    terminal("\e[3;9H\e7\e[H")
    @grid.resize(columns: 4, rows: 2)
    @vt.feed("\e8")
    assert_equal [3, 1], cursor
    terminal("\e[?1049h\e[3;9H\e7\e[H")
    @grid.resize(columns: 4, rows: 2)
    @vt.feed("\e8")
    assert_equal [3, 1], cursor
  end

  def test_tabulators_follow_the_width
    stops = lambda do |bytes = ""|
      @vt.feed("\e[H#{bytes}")
      Array.new(4) { @vt.feed("\t"); @grid.cursor_x }
    end
    terminal(columns: 20)
    assert_equal [8, 16, 19, 19], stops.call
    @grid.resize(columns: 30, rows: 3)
    assert_equal [8, 16, 24, 29], stops.call
    @vt.feed("\e[1;13H\eH")
    @grid.resize(columns: 16, rows: 3)
    assert_equal [8, 12, 15, 15], stops.call
    @grid.resize(columns: 40, rows: 3)
    assert_equal [8, 12, 16, 24], stops.call
    terminal(columns: 5)
    @grid.resize(columns: 10, rows: 3)
    assert_equal [8, 9, 9, 9], stops.call
  end

  def test_a_new_size_resets_the_margins_and_redraws_everything
    terminal("a\r\nb\r\nc\e[2;3r\e[?6h\e[?69h\e[2;5s")
    @grid.clear_damage
    @grid.resize(columns: 10, rows: 4)
    assert_equal [0, 3, 0, 9, [0, 1, 2, 3]], [@grid.scroll_top, @grid.scroll_bottom, @grid.scroll_left, @grid.scroll_right, @grid.damage_rows]
    @grid.resize(columns: 10, rows: 2)
    assert_equal [0, 1], @grid.damage_rows
    [[0, 3], [3, 0], [3, -1], [2.0, 3], [3, 2.0], [nil, 3], ["3", 3]].each do |columns, rows|
      assert_raises(ArgumentError) { @grid.resize(columns: columns, rows: rows) }
      assert_raises(ArgumentError) { Tarazed::Grid.new(columns: columns, rows: rows) }
    end
    assert_equal [10, 2], [@grid.columns, @grid.rows]
  end

  def test_the_screens_have_their_own_margins
    terminal("\e[2;3r\e[?1049h")
    assert_equal [0, 2], [@grid.scroll_top, @grid.scroll_bottom]
    @vt.feed("\e[2;3r\e[?1049l")
    assert_equal [0, 2], [@grid.scroll_top, @grid.scroll_bottom]
  end

  def test_the_alternate_screen_writes_no_history
    terminal("a\r\nb\r\nc\r\nd\e[?1049h1\r\n2\r\n3\r\n4")
    assert_equal [["2", "3", "4"], ["a"]], [@grid.lines, history]
    @vt.feed("\e[3J")
    assert_empty history
  end

  def test_damage_ignores_rows_outside_the_screen
    terminal
    @grid.clear_damage
    [-1, 3, 99].each { |row| assert_same @grid, @grid.mark_damage(row) }
    assert_nil @grid.damage
    assert_equal [0, 2], @grid.mark_damage(2).mark_damage(0).damage_rows
    assert_equal 0..2, @grid.damage
    assert_same @grid, @grid.mark_all_damage
    assert_equal [0, 1, 2], @grid.damage_rows
    assert_same @grid, @grid.clear_damage
  end

  def test_cells_and_the_cursor_through_the_api
    terminal("ab\r\ncd")
    assert_equal ["d", nil, nil, "ab\ncd\n", 1], [@grid[1, 1].text, @grid[9], @grid[9, 0], @grid.text, @grid.history_row]
    @grid.move(x: 1, y: 1)
    @grid.move(x: 2, y: -1, relative: true)
    assert_equal [3, 0], cursor
    @grid.move(x: -9, relative: true)
    assert_equal [0, 0], cursor
    attributes = {bold: true}
    @grid.attributes = attributes
    @grid.put("x")
    attributes[:bold] = false
    assert_equal [{bold: true}, {bold: true}], [@grid.attributes, @grid[0, 0].attributes]
    assert_equal [1, 2, 1, 0], ["a", "あ", "é", "\u0301"].map { |char| Tarazed::Grid.width(char) }
  end

  def test_selected_text
    terminal("one\r\ntwo three four\r\nlast", scrollback: 5)
    assert_equal [["two three", "four", "last"], ["one"]], [@grid.lines, history]
    {[[0, 0], [3, 0]] => "two", [[3, 0], [3, 0]] => "", [[4, 0], [3, 1]] => "three fou", [[3, 1], [4, 0]] => "three fou", [[2, 0], [1, 0]] => "w", [[0, 1], [10, 2]] => "four\nlast", [[2, 2], [9, 9]] => "st\n\n\n\n\n\n\n",
     [[0, 0], [10, 0]] => "two three"}.each do |(start, finish), text|
      assert_equal text, @grid.selection(start, finish), [start, finish].inspect
    end
    assert_equal "one\ntwo three four", @grid.selection([0, 0], [10, 2], history: true)
  end

  def test_links_of_a_row
    terminal("\e]8;;https://a.example\aab\e]8;;https://b.example\acd\e]8;;\a \e]8;;https://b.example\ae\e]8;;\a http://c.example/あ", columns: 60)
    assert_equal [{url: "https://a.example", column: 0, end_column: 2}, {url: "https://b.example", column: 2, end_column: 4}, {url: "https://b.example", column: 5, end_column: 6},
      {url: "http://c.example/あ", column: 7, end_column: 26}], @grid.links(0)
    terminal("\e]8;;https://a.example\ahttps://a.example\e]8;;\a", columns: 60)
    assert_equal [{url: "https://a.example", column: 0, end_column: 17}], @grid.links(0)
  end

  def test_files_of_a_row
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "a.rb"), "")
      terminal("a.rb:12 (a.rb:3:4) none.rb:5 xa.rb:1 \"a.rb:6\"", columns: 60)
      path = File.join(directory, "a.rb")
      assert_equal [{path: path, line: 12, column: 1}, {path: path, line: 3, column: 4}, {path: path, line: 6, column: 1}], @grid.file_paths(0, cwd: directory)
      Dir.chdir(directory) { assert_equal 12, @grid.file_paths(0).first[:line] }
    end
  end
end
