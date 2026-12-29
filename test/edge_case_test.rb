# frozen_string_literal: true

require_relative "test_helper"

# Input at the limits of what the parser and the screen handle.
class EdgeCaseTest < Minitest::Test
  def terminal(*input, columns: 10, rows: 4, scrollback: 100, **options)
    Tarazed::VT.new(Tarazed::Grid.new(columns: columns, rows: rows, scrollback: scrollback), **options).tap { |vt| input.each { |bytes| vt.feed(bytes) } }
  end

  def screen(*input, **options) = terminal(*input, **options).grid.lines.join("\n").sub(/\n+\z/, "")
  def cursor(vt) = [vt.grid.cursor_x, vt.grid.cursor_y]

  # The same bytes must do the same in one piece and one by one.
  def assert_screen(expected, input, **options)
    assert_equal expected, screen(input, **options), input.inspect
    assert_equal expected, screen(*input.b.each_char, **options), input.inspect
  end

  def replies(*input, **options)
    [].tap { |found| Tarazed::VT.new(Tarazed::Grid.new(columns: 10, rows: 4), **options) { |bytes| found << bytes }.tap { |vt| input.each { |bytes| vt.feed(bytes) } } }.join
  end

  def test_bytes_that_are_no_character
    ["\xA0", "\xBF", "\xC1", "\xF5", "\xFF"].each { |byte| assert_equal "\ufffd", screen(byte.b), byte.inspect }
    ["\u00a0", "\u07ff", "\u{100000}", "\u{10fffd}"].each { |char| assert_equal char, terminal(char).grid[0, 0].text, char.inspect }
  end

  def test_control_characters_and_unknown_bytes_inside_sequences
    ["\0", "\x01", "\x1c", "\x1f", "\x7f"].each { |byte| assert_screen("  x", "\e[#{byte}3Gx") }
    ["1;5H", "?@", "0~", "@"].each { |rest| assert_screen("x", "\e[\x80#{rest}x".b) }
    assert_screen("q", "\e(/0q")
    assert_screen("─", "\e(0q")
    assert_screen("  x", "\e(B\x9b2Cx".b)
    assert_screen("cx", "abc\e[1G\e[2'~\e[2Gx")
    assert_equal :underline, terminal(*"\e[4 q".chars).grid.cursor_shape
    assert_equal :underline, terminal("\e[4 q\e[7 q").grid.cursor_shape
  end

  def test_strings_end_only_where_they_should
    ["Ü", "ߜ", "ࠜ", "〜", "俜", "＜", "😜", "\u{10031c}", "a\u009cb", "C:\\dir"].each do |title|
      ["\a", "\e\\", "\x9c".b].each do |finish|
        vt = terminal("\e]0;#{title}".b + finish + "x")
        assert_equal [title, "x"], [vt.title, vt.grid.lines[0]], [title, finish].inspect
      end
    end
    assert_equal ["ab", "x"], terminal("\e]0;a\x1fb\ax").then { |vt| [vt.title, vt.grid.lines[0]] }
    ["\e]\x9cx", "\e]0;a\xC3\ax", "\e]0;a\xC1\x9cx", "\e]0;a\xF5\x9cx"].each { |input| assert_screen("x", input.b) }
    assert_screen("─", "\e]0;abc\e(0q")
  end

  def test_empty_parameters
    assert_screen("a", "a\e[1;T")
    assert_screen("  c", "abc\e[2G\e[;1K".sub(";1K", "1K"))
    assert_screen("a", "abc\e[2G\e[;K")
    assert_equal [false, true], ["\e[1;mx", "\e[1mx"].map { |input| !!terminal(input).grid[0, 0].attributes[:bold] }
    assert_equal [nil, 1], ["\e[4:mx", "\e[4mx"].map { |input| terminal(input).grid[0, 0].attributes[:underline] }
    [89, 98, 99, 108].each { |code| assert_equal [nil, nil], terminal("\e[#{code}mx").grid[0, 0].then { |cell| [cell.foreground, cell.background] } }
    {"\e[?69h\e[3;s" => [2, 9], "\e[?69h\e[;5s" => [0, 4], "\e[?69h\e[2;99s" => [1, 9]}.each { |input, margins| assert_equal margins, terminal(input).grid.then { |grid| [grid.scroll_left, grid.scroll_right] } }
  end

  def test_a_color_without_its_value_takes_nothing_from_the_next_parameters
    cell = terminal("\e[38:5;5;1mx").grid[0, 0]
    assert_equal [nil, {blink: true, bold: true}], [cell.foreground, cell.attributes]
  end

  def test_the_mouse_reports_a_release_without_its_button
    assert_equal ["\e[M#!!", "\e[M/!!"], [{}, {alt: true, shift: true}].map { |keys| terminal("\e[?1000h").mouse(button: :left, column: 0, row: 0, action: :release, **keys) }
  end

  def test_modes_after_a_reset
    report = ->(input, modes) { replies(input + modes.map { |mode| "\e[#{mode}$p" }.join).scan(/;(\d)\$y/).flatten.map(&:to_i) }
    assert_equal [2, 2, 1, 1, 2], report.call("\e[4h\e[?1h\e[?7l\e[?25l\e[?69h\e[!p", %w[4 ?1 ?7 ?25 ?69])
    modes = [1000, 1002, 1003]
    modes.permutation(2) do |first, second|
      assert_equal modes.map { |mode| mode == second ? 1 : 2 }, report.call("\e[?#{first}h\e[?#{second}h", modes.map { |mode| "?#{mode}" })
      assert_equal modes.map { |mode| mode == first ? 1 : 2 }, report.call("\e[?#{first}h\e[?#{second}l", modes.map { |mode| "?#{mode}" })
    end
    {"\e(0\ecq" => "q", "\e)0\x0e\ecq" => "q", "\e(0\e7\ec\e8q" => "q", "\x0e\ec\e(0q" => "─", "\x0e\e[!p\e(0q" => "─", "\e8\e(0q" => "─"}.each { |input, text| assert_screen(text, input) }
    assert_equal "now", terminal("\e]0;old\a\e[22t\ec\e]0;now\a\e[23t").title
    assert_equal [1], report.call("\e[?1000l\e[?1000s\ec\e[?1000h\e[?1000r", ["?1000"])
    assert_equal "\e[?0u", replies("\e[?1049h\e[?u")
  end

  def test_titles_come_back_in_order
    vt = terminal("\e]0;a\a\e[22t\e]0;b\a\e[22t\e]0;c\a")
    assert_equal %w[b a a], Array.new(3) { vt.feed("\e[23t").title }
  end

  def test_colors_and_links_with_odd_values
    vt = terminal("\e]8;;http://x.test/a;b\ax")
    assert_equal "http://x.test/a;b", vt.grid[0, 0].hyperlink
    ask = ->(target, input) { target.replies.clear; target.feed(input).replies.join }
    vt = terminal("\e]4;0;#010203\a")
    vt.theme = {foreground: [0, 0, 0]}
    ["\e]4;x;#ffffff\a", "\e]4;5\a", "\e]4;256;#ffffff\a", "\e]104;x\a"].each { |input| vt.feed(input) }
    assert_equal "\e]4;0;rgb:0101/0202/0303\e\\", ask.call(vt, "\e]4;0;?\a")
    assert_equal "\e]4;0;rgb:abab/dede/0101\e\\", ask.call(vt, "\e]4;0;#abcdef012;0;?\a")
    vt.feed("\e]10;#111111;#222222;#333333\a")
    colors = [10, 11, 12].map { |code| ask.call(vt, "\e]#{code};?\a") }
    assert_equal [10, 11, 12].zip(%w[1111 2222 3333]).map { |code, part| "\e]#{code};rgb:#{part}/#{part}/#{part}\e\\" }, colors
  end

  def test_wide_characters_in_narrow_places
    assert_screen("日\n本", "日本", columns: 1, rows: 2)
    vt = terminal("a日\e[2G\u0301")
    assert_equal ["a\u0301日", [1, 2, 0]], [vt.grid.lines[0], 3.times.map { |column| vt.grid[0, column].width }]
    vt = terminal("⸻\u0301x")
    assert_equal [2, "x"], [vt.grid[0, 0].width, vt.grid[0, 2].text]
    assert_screen("", "日本\e[2G\e[2'~")
    assert_screen("", "日本\e[?69h\e[1;3s\e[1G\e[2'}", columns: 4)
  end

  def test_the_width_of_characters
    assert_equal [1, 1, 1, 2, 0], ["a", " ", "~", "日", "\u0301"].map { |char| Tarazed::Grid.width(char) }
    ["日", "日本"].each { |text| assert_equal [2, 0], terminal(text).grid.cells[0].first(2).map(&:width) }
    assert_screen("xyabc", "abc\r\e[4hxy")
    # A character that becomes wide moves to the next row with the mark that widened it.
    assert_screen("a\n☁️", "a☁\ufe0f", columns: 2)
  end

  def test_text_continues_on_the_next_row_only_until_it_is_changed
    selected = ->(input) { terminal(input, columns: 4).grid.selection([0, 0], [4, 1]) }
    {
      "abcdef" => "abcdef", "abcdef\e[1;3H\e[K" => "ab\nef", "abcdef\e[1;2H\e[1K" => "  cdef", "abcdef\e[1;1H\e[4X" => "\nef", "abcdef\e[1;1H\e[2X" => "  cdef",
      "abcdef\e[1;1H\e[P" => "bcd\nef", "abcdef\e[1;1H\e['}" => " abc\n ef", "abcdefghij\e[?69h\e[1;3s\e[S" => "efgd\nij h"
    }.each { |input, text| assert_equal text, selected.call(input), input.inspect }
    assert_screen("abc", "ab\e['}c")
  end

  def test_the_margins_hold_the_cursor_and_the_text
    assert_equal [0, 1], cursor(terminal("\e[1;2r\e[2;1H\e[B"))
    grid = terminal("ab").grid
    grid.move(x: 0, y: -5)
    assert_equal [0, 0], [grid.cursor_x, grid.cursor_y]
    grid.margins(0, 3)
    grid.side_margins(0, 3)
    assert_equal [0, 3, 0, 9], [grid.scroll_top, grid.scroll_bottom, grid.scroll_left, grid.scroll_right]
    # One column stays out of the margins.
    assert_screen("0  1234567", "0123456789\e[?69h\e[2;10s\e[1;2H\e[2'}")
    vt = terminal("a\r\nb")
    vt.grid.clear_damage
    vt.feed("\eM")
    assert_equal [0, 1], vt.grid.damage_rows
    assert_equal 4, terminal("a\e[99S").grid.scrollback.length
    assert_equal [0, 0], cursor(terminal("\e[2;2H\e[?47h\e[H\e[?47l"))
  end

  def test_scrolling_between_narrow_side_margins
    text = "0123456789\r\nabcdefghij"
    assert_screen("0bcdefghij\na", "#{text}\e[?69h\e[2;10s\e[S")
    assert_screen("01cdefghij\nab", "#{text}\e[?69h\e[3;10s\e[S")
    vt = terminal("zz\r\nabcdefghij\e[2;4r\e[?69h\e[1;3s\e[S", columns: 4)
    assert_equal "efgd\nij h", vt.grid.selection([0, 1], [4, 2])
    # The rows above and below the margins do not take part, however long the text is.
    assert_equal ["0123", "wxyz", "ABCD", ""], terminal("\e[2;3r#{[*"0".."9", *"a".."z", *"A".."D"].join}", columns: 4, scrollback: 0).grid.lines
  end

  def test_a_new_row_changes_the_row_that_the_cursor_left
    vt = terminal("a")
    vt.grid.clear_damage
    assert_equal [0, 1], vt.feed("\n").grid.damage_rows
  end

  def test_tab_stops_outside_the_screen_are_forgotten
    vt = terminal("\e[6G\eH\r")
    [5, 10].each { |columns| vt.resize(columns: columns, rows: 4) }
    assert_equal [8, 0], cursor(vt.feed("\t"))
  end

  def test_a_new_height_keeps_the_text_and_the_place
    vt = terminal("ab")
    vt.resize(columns: 10, rows: 6)
    assert_equal "abc", vt.feed("c").grid.text.rstrip
    vt = terminal("\e]133;A\a$ \e]133;B\als", "\e[?1049h")
    vt.resize(columns: 10, rows: 6)
    vt.feed("\e[?1049l\e]133;C\a\r\nx\r\n\e]133;D;0\a")
    assert_equal ["ls"], vt.commands.map(&:input)
  end

  def test_a_new_width_lays_the_lines_out_again
    vt = terminal("abcd\e[?1049h", columns: 4)
    vt.resize(columns: 2, rows: 4)
    assert_equal "ab\ncd\ne", vt.feed("\e[?1049le").grid.text.rstrip

    # A full screen stays full. One that was cleared does not get its old lines back.
    vt = terminal("1\r\n2\r\naaaabb\r\ncc", columns: 4, rows: 3)
    vt.resize(columns: 8, rows: 3)
    assert_equal %w[2 aaaabb cc], vt.grid.lines
    vt = terminal("1\r\n2\r\n3\r\n4\r\n\e[H\e[2Jaaaabb", columns: 4, rows: 3)
    vt.resize(columns: 8, rows: 3)
    assert_equal ["aaaabb", "", ""], vt.grid.lines

    vt = terminal("日本", columns: 4)
    vt.resize(columns: 1, rows: 4)
    assert(vt.grid.cells.all? { |row| row.length == 1 })
    vt = terminal(10.times.map { |index| "#{index}\r\n" }.join)
    vt.resize(columns: 5, rows: 4)
    assert_equal [5], vt.grid.scrollback.each.map(&:length).uniq
  end

  def test_rows_are_found_again_after_a_new_width
    [100, 3].each do |limit|
      vt = terminal("0\r\n1\r\n2\r\n3\r\nabcdefgh\r\n5\r\n6", columns: 4, rows: 2, scrollback: limit)
      grid = vt.grid
      rows = -> { grid.scrollback.to_a + grid.cells }
      before = rows.call
      first = grid.scrollback.total - grid.scrollback.length
      moved = grid.resize(columns: 2, rows: 2)
      after = rows.call
      base = grid.scrollback.total - grid.scrollback.length
      before.each_with_index do |row, index|
        found = moved.call(first + index) - base
        next if found.negative?

        assert_equal row.first(2).map(&:text), after.fetch(found).map(&:text), [limit, index].inspect
      end
      assert_equal grid.history_row, moved.call(first + before.length - 1)
    end
    grid = terminal("ab\r\ncd", columns: 2).grid
    moved = grid.resize(columns: 1, rows: 4)
    assert_equal [0, 2], [moved.call(0), moved.call(1)]
  end

  def test_the_rows_from_a_prompt_on_are_cut
    grid = terminal("$ abcdef").grid
    grid.resize(columns: 5, rows: 4, fixed_row: 0)
    assert_equal ["$ abc", 4, false], [grid.lines[0], grid.cursor_x, grid.wrap_pending?]
    # The scrollback has lost the row where the prompt began. The rows that are still there keep their text.
    grid = terminal("$ abcdef\r\nghijklmn\r\nopqrstuv\r\nx", rows: 2, scrollback: 1).grid
    grid.resize(columns: 5, rows: 2, fixed_row: 0)
    assert_equal "ghijklmn", grid.scrollback[0].map(&:text).join.rstrip
    grid = terminal("1\r\n2\r\n3\r\n4\r\nabcdef\r\n$ ghijkl", rows: 2, scrollback: 2).grid
    grid.resize(columns: 4, rows: 3, fixed_row: 5)
    assert_equal ["abcd", "ef", "$ gh"], grid.lines
  end

  def test_long_histories
    grid = Tarazed::Grid.new(columns: 2, rows: 1, scrollback: 20_000)
    line = (0...10).to_a.join
    grid.put_ascii(line)
    10_003.times { grid.linefeed }
    grid.carriage_return
    grid.put_ascii("x")
    grid.resize(columns: 4, rows: 1)
    # The line that the limit of the new layout would cut is laid out as a whole.
    texts = grid.scrollback.first(6).map { |row| row.map(&:text).join.rstrip }.reject(&:empty?)
    assert_equal line, texts.join
    assert_includes [%w[0123 4567 89], %w[01 23 45 67 89]], texts
  end

  def test_the_input_of_a_command_ends_at_the_cursor
    vt = terminal("\e]133;A\a$ \e]133;B\als ghost\e[6D\e]133;C\a\r\n\e]133;D;0\a", columns: 20)
    assert_equal "ls", vt.commands[0].input
    vt = terminal("#{"x\r\n" * 20}\e]133;A\a$ \e]133;B\als\e]133;C\a\r\n\e]133;D;0\a", scrollback: 2)
    assert_equal "ls", vt.commands[0].input
  end

  def test_the_input_of_a_command_leaves_out_the_text_below_it
    vt = terminal("#{"x\r\n" * 20}status\e[H\e]133;A\a$ \e]133;B\als\e]133;C\a\e]133;D;0\a", scrollback: 2)
    assert_equal "ls", vt.commands[0].input
  end

  def test_an_accent_does_not_reach_the_next_character
    assert_equal ["a\u0301日", 1], terminal("a日\e[2G\u0301").then { |vt| [vt.grid.lines[0], vt.grid.cursor_x] }
  end

  def test_a_wide_character_on_a_screen_of_one_column
    vt = terminal("日", columns: 1)
    assert_equal ["日", 1, [1] * 4], [vt.grid.lines[0], vt.grid[0, 0].width, vt.grid.cells.map(&:length)]
  end

  def test_the_scrollback_keeps_its_own_copy
    cell = Tarazed::Cell.new(text: +"a", width: 1, foreground: nil, background: nil, attributes: {})
    row = [cell, cell.dup.freeze]
    scrollback = Tarazed::Scrollback.new(5)
    scrollback.push(row)
    row.each { |entry| entry.text << "b" }
    row.clear
    assert_equal %w[a a], scrollback[0].map(&:text)
  end

  def test_closing_lets_the_program_finish_and_ends_the_reader
    skip("uses a Unix signal") if Gem.win_platform?
    env = {"RUBYOPT" => nil, "BUNDLER_SETUP" => nil}
    before = Thread.list
    code = 'trap("HUP") { sleep 0.2; exit!(3) }; puts 1; $stdout.flush; sleep 0.05; puts 2; $stdout.flush; sleep'
    pty = Tarazed::PTY.new(command: [RbConfig.ruby, "--disable-gems", "-e", code], env: env, queue_limit_bytes: 1)
    500.times { pty.pending? ? break : sleep(0.01) }
    sleep 0.1
    pty.close
    assert_equal 3, pty.status.exitstatus
    100.times { (Thread.list - before).empty? ? break : sleep(0.01) }
    assert_empty Thread.list - before
  end

  def test_a_program_waits_while_its_output_is_not_read
    skip("uses a Unix terminal") if Gem.win_platform?
    Dir.mktmpdir do |directory|
      done = File.join(directory, "done")
      code = '$stdout.write("x" * 1_000_000); $stdout.flush; File.write(ARGV[0], "")'
      pty = Tarazed::PTY.new(command: [RbConfig.ruby, "--disable-gems", "-e", code, done], env: {"RUBYOPT" => nil, "BUNDLER_SETUP" => nil}, queue_limit_bytes: 1_000)
      500.times { pty.pending? ? break : sleep(0.01) }
      sleep 0.2
      refute_path_exists done
      nil while pty.read(timeout: 5)
      assert_path_exists done
      pty.close
    end
  end

  def test_programs
    skip("uses a Unix shell") if Gem.win_platform?
    assert_equal "terminal command required", assert_raises(ArgumentError) { Tarazed::PTY.new(command: []) }.message
    # The reader waits while the queue is full, and goes on when it is read.
    env = {"RUBYOPT" => nil, "BUNDLER_SETUP" => nil}
    pty = Tarazed::PTY.new(command: [RbConfig.ruby, "--disable-gems", "-e", "5.times { |index| puts index; $stdout.flush; sleep 0.02 }"], env: env, queue_limit_bytes: 1)
    text = +""
    while (data = pty.read(timeout: 5))
      text << data
    end
    assert_equal %w[0 1 2 3 4], text.split
    pty.close

    pty = Tarazed::PTY.new(command: [RbConfig.ruby, "--disable-gems", "-e", "puts 1; $stdout.flush; sleep"], env: env, columns: 20, rows: 5)
    500.times { pty.pending? ? break : sleep(0.01) }
    assert_predicate pty, :pending?
    pty.resize(columns: 20, rows: 7)
    assert_equal [20, 7], [pty.grid.columns, pty.grid.rows]
    pty.resize(columns: 30, rows: 7)
    assert_equal [30, 7], [pty.grid.columns, pty.grid.rows]
    assert_equal [7, 30], pty.reader.winsize
    pty.close
    assert_nil pty.read

    pty = Tarazed::PTY.new(command: ["true"])
    Process.wait(pty.pid)
    refute_predicate pty, :alive?
    pty.close
  end
end
