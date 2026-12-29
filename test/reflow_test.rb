# frozen_string_literal: true

require_relative "test_helper"

class ReflowTest < Minitest::Test
  TEXT = "alpha beta gamma\r\n日本語のとても長い行\r\n\r\n\e[4mstyled and long enough\e[0m\r\nlast"

  def terminal(columns, rows, text = "", scrollback: 100)
    grid = Tarazed::Grid.new(columns: columns, rows: rows, scrollback: scrollback)
    [grid, Tarazed::VT.new(grid).tap { |vt| vt.feed(text) }]
  end

  def content(grid)
    rows = (grid.scrollback.to_a + grid.cells).map { |row| row.map(&:text).join.rstrip }
    rows.pop while rows.last == ""
    [rows, grid.cursor_x, grid.history_row, grid.wrap_pending?]
  end

  def test_the_primary_screen_can_be_resized_again_behind_the_alternate_one
    grid, vt = terminal(8, 3, "12345678\e[?1049h")
    [4, 8, 4, 8].each { |columns| vt.resize(columns: columns, rows: 3) }
    vt.feed("\e[?1049l")

    assert_equal [["12345678"], 7, 0, true], content(grid)
  end

  def test_a_resized_terminal_looks_like_one_that_always_had_the_size
    [2, 5, 7, 10, 16, 40].permutation(3) do |first, second, last|
      resized, vt = terminal(first, 4, TEXT)
      vt.resize(columns: second, rows: 6)
      vt.resize(columns: last, rows: 5)
      fresh, fresh_vt = terminal(last, 5, TEXT)
      assert_equal content(fresh), content(resized), [first, second, last].inspect
      assert(resized.cells.all? { |row| row.length == last })

      [vt, fresh_vt].each { |item| item.feed(" and more\r\nend") }
      assert_equal content(fresh), content(resized)
    end
  end

  def test_full_screen_programs_do_not_stop_the_shell_from_being_laid_out
    grid, vt = terminal(10, 4, "0123456789abcdef\r\n$ \e[?1049h\e[Hfull screen")
    vt.resize(columns: 20, rows: 4)
    assert_equal "full scree", grid.lines.first
    vt.feed("\e[?1049l")
    assert_equal ["0123456789abcdef", "$"], grid.lines.first(2)
    assert_equal [2, 1], [grid.cursor_x, grid.cursor_y]
  end

  def test_a_cleared_screen_does_not_get_old_lines_back
    grid, vt = terminal(10, 3, "one\r\ntwo\r\nthree\r\nfour\e[H\e[2J$ ")
    vt.resize(columns: 8, rows: 3)
    assert_equal ["$", "", ""], grid.lines
  end

  def test_commands_move_with_their_rows_and_the_prompt_is_cut
    grid, vt = terminal(10, 5, "0123456789abcde\r\n\e]133;A\a$ \e]133;B\ax\e]133;C\a\r\nresult of x\r\n\e]133;D;0\a\e]133;A\a$ \e]133;B\atyped text")
    vt.resize(columns: 5, rows: 5)
    rows = (grid.scrollback.to_a + grid.cells).map { |row| row.map(&:text).join.rstrip }
    assert_equal ["01234", "56789", "abcde", "$ x", "resul", "t of", "x", "$ typ", "xt"], rows
    command = vt.commands.first
    assert_equal [3, 3..7], [command.prompt_row, command.output_range]
  end

  def test_the_scrollback_limit_holds_and_row_numbers_stay_unique
    grid, vt = terminal(20, 2, Array.new(30) { |i| "#{i} #{"x" * 15}" }.join("\r\n"), scrollback: 10)
    first = grid.scrollback.total - grid.scrollback.length
    vt.resize(columns: 6, rows: 2)
    assert_equal 10, grid.scrollback.length
    assert_operator grid.scrollback.total - grid.scrollback.length, :>=, first
    assert(grid.scrollback.all?(&:frozen?))
  end

  def test_the_cursor_and_the_end_of_a_line_stay_together
    [1, 2, 3, 4, 5, 6, 7, 11].permutation(2) do |first, last|
      ["12345", "123456", "日本語", "a日本語b", "12", "", "\e[4m  \e[m", "ab\e[1;1H", "abcdef\e[1;2H"].each do |text|
        next if [first, last].min == 1 && text.include?("日")

        grid, vt = terminal(first, 9, text)
        before = grid.selection([0, 0], [grid.columns, 8]).rstrip
        vt.resize(columns: last, rows: 9)
        assert_equal before, grid.selection([0, 0], [last, 8]).rstrip, [first, last, text].inspect
        fresh, = terminal(last, 9, text)
        assert_equal content(fresh), content(grid), [first, last, text].inspect unless text.include?("H")
      end
    end
  end

  def test_the_cursor_behind_the_text_stays_on_the_screen
    grid, vt = terminal(10, 4, "ab\e[1;9H")
    vt.resize(columns: 4, rows: 4)
    vt.feed("x")
    assert_equal ["ab", "", "x", ""], grid.lines
  end

  def test_wide_characters_wrap_as_a_whole
    grid, vt = terminal(8, 6, "a日本語b")
    {4 => ["a日", "本語", "b"], 3 => ["a日", "本", "語b"], 2 => ["a", "日", "本", "語", "b"], 5 => ["a日本", "語b"], 7 => ["a日本語", "b"], 9 => ["a日本語b"]}.each do |columns, lines|
      vt.resize(columns: columns, rows: 6)
      assert_equal lines, grid.lines.first(lines.length), columns
      assert_empty grid.lines.drop(lines.length).join
    end
  end

  def test_rows_that_a_full_screen_had_come_back
    grid, vt = terminal(4, 3, "1234567890abcdefghij")
    vt.resize(columns: 10, rows: 3)
    assert_equal [["1234567890", "abcdefghij", ""], 0], [grid.lines, grid.scrollback.length]
    grid, vt = terminal(10, 3, "one\r\ntwo\r\nthree\r\nfour\r\nfive")
    vt.resize(columns: 12, rows: 5)
    assert_equal ["three", "four", "five", "", ""], grid.lines
    vt.resize(columns: 10, rows: 2)
    assert_equal ["four", "five"], grid.lines
  end

  def test_the_alternate_screen_changes_nothing_about_the_primary_one
    [0, 3, 5, 6, 8, 11, 12, 15].product([3, 4, 5, 6, 7, 12]) do |length, columns|
      direct, direct_vt = terminal(8, 4, "0123456789abcde"[0, length])
      hidden, hidden_vt = terminal(8, 4, "0123456789abcde"[0, length] + "\e[?1049h")
      [direct_vt, hidden_vt].each { |vt| vt.resize(columns: columns, rows: 4) }
      hidden_vt.feed("\e[?1049l")
      assert_equal content(direct), content(hidden), [length, columns].inspect
      [direct_vt, hidden_vt].each { |vt| vt.feed("xy") }
      assert_equal content(direct), content(hidden), [length, columns].inspect
    end
  end

  def test_a_wrapped_line_whose_rest_was_erased
    grid, vt = terminal(4, 3, "0123x\e[2K\e[A")
    vt.resize(columns: 8, rows: 3)
    assert_equal ["0123", "", ""], grid.lines
    grid, vt = terminal(4, 3, "0123x\e[2K\r\n")
    vt.resize(columns: 3, rows: 3)
    assert_equal ["012", "3", ""], grid.lines
  end

  def test_the_first_row_of_the_screen_stays_the_first
    grid, vt = terminal(4, 3, "aaaabbbb\r\n\r\n\e[2;1H\e[J")
    vt.resize(columns: 2, rows: 3)
    assert_equal [%w[aa aa], ["bb", "bb", ""]], [grid.scrollback.map { |row| row.map(&:text).join }, grid.lines]
    # Here it is the second row of a line.
    grid, vt = terminal(4, 3, "aabbccdd\r\ne\r\nf\e[H")
    vt.resize(columns: 2, rows: 3)
    assert_equal [%w[aa bb], %w[cc dd e]], [grid.scrollback.map { |row| row.map(&:text).join }, grid.lines]
  end

  def test_a_prompt_that_is_cut_keeps_the_cursor_on_the_screen
    [4, 7].each do |columns|
      grid, vt = terminal(10, 3, "\e]133;A\a$ \e]133;B\atyped")
      vt.resize(columns: columns, rows: 3)
      assert_equal [columns - 1, 0, false], [grid.cursor_x, grid.cursor_y, grid.wrap_pending?]
    end
  end

  def test_a_history_that_begins_with_a_line_just_too_long
    grid, vt = terminal(4, 2, "abcdef\r\n" + "x\r\n" * 10_000, scrollback: 20_000)
    vt.resize(columns: 6, rows: 2)
    assert_equal ["abcdef", "x"], grid.scrollback.first(2).map { |row| row.map(&:text).join.rstrip }
  end

  def test_only_the_end_of_a_very_long_history_is_laid_out_but_no_line_is_torn
    long = "0123456789ab"
    [-1, 0, 1, 2, 3].each do |cut| # the row of the long line at which the last 10,000 rows of the history begin
      after = 10_000 - 3 + cut
      grid, vt = terminal(4, 2, "a\r\n" * 5 + long + "\r\n" + "b\r\n" * after + "$ \r\n\e]133;A\a> ", scrollback: 20_000)
      vt.feed("\e]133;B\a\e]133;C\a\e]133;D;0\a")
      vt.resize(columns: 6, rows: 2)
      rows = (grid.scrollback.to_a + grid.cells).map { |row| row.map(&:text).join.rstrip }
      assert_equal cut < 3 ? %w[012345 6789ab] : %w[0123 4567 89ab], rows.grep(/\d/), cut
      assert_equal ">", rows[vt.commands[0].prompt_row - grid.scrollback.total + grid.scrollback.length], cut
    end
  end
end
