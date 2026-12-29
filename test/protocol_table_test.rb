# frozen_string_literal: true

require_relative "test_helper"

class ProtocolTableTest < Minitest::Test
  def setup
    @vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 20, rows: 4))
    @grid = @vt.grid
  end

  def replies(bytes)
    before = @vt.replies.length
    @vt.feed(bytes)
    @vt.replies.drop(before)
  end

  def test_keys
    plain = {up: "\e[A", down: "\e[B", right: "\e[C", left: "\e[D", home: "\e[H", end: "\e[F", insert: "\e[2~", delete: "\e[3~", page_up: "\e[5~", page_down: "\e[6~", f1: "\eOP", f2: "\eOQ", f3: "\eOR", f4: "\eOS",
      f5: "\e[15~", f6: "\e[17~", f7: "\e[18~", f8: "\e[19~", f9: "\e[20~", f10: "\e[21~", f11: "\e[23~", f12: "\e[24~", enter: "\r", tab: "\t", backspace: "\x7f", escape: "\e", "a" => "a", "日" => "日"}
    plain.each { |name, bytes| assert_equal bytes, @vt.key(name), name }
    {[:up, :shift] => "\e[1;2A", [:home, :alt] => "\e[1;3H", [:end, :shift, :alt] => "\e[1;4F", [:left, :control] => "\e[1;5D", [:down, :shift, :control] => "\e[1;6B", [:right, :alt, :control] => "\e[1;7C",
     [:up, :shift, :alt, :control] => "\e[1;8A", [:delete, :shift] => "\e[3;2~", [:f5, :alt] => "\e[15;3~", [:f1, :shift] => "\e[1;2P", [:f4, :control] => "\e[1;5S", [:tab, :shift] => "\e[Z", [:enter, :shift] => "\r", [:enter, :alt] => "\e\r",
     ["a", :control] => "\x01", ["Z", :control] => "\x1a", ["z", :alt, :control] => "\e\x1a", ["@", :control] => "\0", ["_", :control] => "\x1f", ["[", :control] => "\e", ["1", :control] => "1", ["`", :control] => "`", ["{", :control] => "{",
     [" ", :control] => "\0", [" ", :alt] => "\e ", ["x", :alt] => "\ex", ["ab", :control] => "ab"}.each do |(name, *modifiers), bytes|
      assert_equal bytes, @vt.key(name, **modifiers.to_h { |modifier| [modifier, true] }), [name, *modifiers].inspect
    end
    @vt.feed("\e[?1h")
    assert_equal ["\eOA", "\eOH", "\e[1;2A", "\e[2~"], [@vt.key(:up), @vt.key(:home), @vt.key(:up, shift: true), @vt.key(:insert)]
  end

  def test_unambiguous_keys
    @vt.feed("\e[=1u")
    {["escape"] => "\e[27u", ["enter", :alt] => "\e[13;3u", ["a", :shift, :alt] => "\e[97;4u", ["A", :shift, :alt, :control] => "\e[97;8u", ["a", :shift] => "a", ["f3", :alt] => "\e[13;3~", ["f1", :control] => "\e[1;5P", ["f4"] => "\e[S",
     ["home"] => "\e[H", ["ab", :control] => "ab"}.each do |(name, *modifiers), bytes|
      assert_equal bytes, @vt.key(name, **modifiers.to_h { |modifier| [modifier, true] }), [name, *modifiers].inspect
    end
  end

  def test_the_stack_of_key_modes
    asked = ->(bytes) { replies("#{bytes}\e[?u").last }
    ["\e[>1u" => 1, "\e[>0u" => 0, "\e[<u" => 1, "\e[=1;3u" => 0, "\e[=1;2u" => 1, "\e[=0;2u" => 1, "\e[=0;3u" => 1, "\e[=2;1u" => 0, "\e[=3;1u" => 1, "\e[<99u" => 0].first.each do |bytes, flags|
      assert_equal "\e[?#{flags}u", asked.call(bytes), bytes.inspect
    end
    # Sixteen entries fit, with the one that is always there.
    setup
    assert_equal "\e[?1u", asked.call("\e[=1u#{"\e[>0u" * 15}\e[<15u")
    setup
    assert_equal "\e[?0u", asked.call("\e[=1u#{"\e[>0u" * 16}\e[<15u")
    setup
    assert_equal ["\e[?0u", "\e[?1u"], [asked.call("\e[?1049h\e[>1u\e[?1049l"), asked.call("\e[?1049h")]
  end

  def test_mouse_reports
    report = ->(button, **options) { @vt.mouse(button: button, column: 2, row: 3, **options) }
    codes = {left: 0, 0 => 0, middle: 1, 1 => 1, right: 2, 2 => 2, wheel_up: 64, wheel_down: 65, wheel_left: 66, wheel_right: 67, nil => 3}
    codes.each_key { |button| assert_equal "", report.call(button) }
    [1000, 1002, 1003].each do |mode|
      setup
      @vt.feed("\e[?#{mode}h")
      codes.each { |button, code| assert_equal "\e[M#{(32 + code).chr}#\x24".b, report.call(button), button.inspect }
      assert_equal ["\e[M'#\x24".b, "\e[MC#\x24".b.sub("C", "\x63".b)], [report.call(:left, action: :release, shift: true), report.call(:wheel_up, action: :release)]
      @vt.feed("\e[?1006h")
      codes.each { |button, code| assert_equal "\e[<#{code};3;4M", report.call(button), button.inspect }
      assert_equal ["\e[<4;3;4M", "\e[<8;3;4M", "\e[<16;3;4M", "\e[<30;3;4m"],
        [report.call(:left, shift: true), report.call(:left, alt: true), report.call(:left, control: true), report.call(:right, action: :release, shift: true, alt: true, control: true)]
      assert_equal [mode == 1000 ? "" : "\e[<32;3;4M", mode == 1003 ? "\e[<35;3;4M" : ""], [report.call(:left, action: :move), report.call(nil, action: :move)]
      assert_equal "\e[<0;1;1M", @vt.mouse(button: :left, column: -5, row: -1)
      @vt.feed("\e[?#{mode}l")
      assert_equal "", report.call(:left)
    end
    @vt.feed("\e[?1006l\e[?1003h\e[?1000h")
    assert_equal ["", "\e[M \xff\xff".b, "", "", "\e[M !!".b],
      [report.call(:left, action: :move), *[[222, 222], [223, 0], [0, 223], [-3, -3]].map { |column, row| @vt.mouse(button: :left, column: column, row: row) }]
    @vt.feed("\e[?1006h")
    assert_equal "\e[<0;224;301M", @vt.mouse(button: :left, column: 223, row: 300)
  end

  def test_paste_and_focus
    assert_equal ["a\e[201~", "", ""], [@vt.paste("a\e[201~"), @vt.focus(active: true), @vt.focus(active: false)]
    @vt.feed("\e[?2004h")
    ["a\e[201~b", "a\e[20\e[201~1~b", "\e\e[201~[201~", "日本\e[201~"].each do |text|
      pasted = @vt.paste(text)
      assert_equal [1, Encoding::UTF_8], [pasted.scan("\e[201~").length, pasted.encoding], text.inspect
      assert pasted.start_with?("\e[200~") && pasted.end_with?("\e[201~")
    end
    assert_equal "\e[200~日本\n\e[A\e[201~", @vt.paste("日本\n\e[A")
  end

  def test_renditions
    {"1" => {bold: true}, "2" => {dim: true}, "3" => {italic: true}, "4" => {underline: 1}, "4:0" => {}, "4:1" => {underline: 1}, "4:5" => {underline: 5}, "5" => {blink: true}, "6" => {blink: true}, "7" => {inverse: true}, "8" => {hidden: true},
     "9" => {strikethrough: true}, "21" => {underline: 2}, "58;5;3" => {underline_color: 3}, "58;2;1;2;3" => {underline_color: [1, 2, 3]}, "58:2::1:2:3" => {underline_color: [1, 2, 3]}, "1;3;4" => {bold: true, italic: true, underline: 1}, "1;;3" => {italic: true},
     "10" => {}, "26" => {}, "50" => {}}.each do |parameters, attributes|
      setup
      @vt.feed("\e[#{parameters}mx")
      assert_equal [attributes, nil, nil], [@grid[0, 0].attributes, @grid[0, 0].foreground, @grid[0, 0].background], parameters
    end
    all = {bold: true, dim: true, italic: true, underline: 1, blink: true, inverse: true, hidden: true, strikethrough: true, underline_color: 3}
    {22 => %i[bold dim], 23 => %i[italic], 24 => %i[underline], 25 => %i[blink], 27 => %i[inverse], 28 => %i[hidden], 29 => %i[strikethrough], 59 => %i[underline_color], 0 => all.keys}.each do |code, removed|
      setup
      @vt.feed("\e[1;2;3;4;5;7;8;9;58;5;3m\e[#{code}mx")
      assert_equal all.reject { |name, _| removed.include?(name) }, @grid[0, 0].attributes, code
    end
  end

  def test_colors_of_text
    colors = lambda do |parameters|
      setup
      @vt.feed("\e[#{parameters}mx")
      [@grid[0, 0].foreground, @grid[0, 0].background]
    end
    (0..7).each do |index|
      assert_equal [[index, nil], [nil, index], [index + 8, nil], [nil, index + 8]], [30, 40, 90, 100].map { |base| colors.call(base + index) }
    end
    {"31;42;39" => [nil, 2], "31;42;49" => [1, nil], "31;42;0" => [nil, nil], "38;5;200" => [200, nil], "48;5;0" => [nil, 0], "38;5;999" => [255, nil], "38;2;1;2;3" => [[1, 2, 3], nil], "48;2;0;255;256" => [nil, [0, 255, 255]],
     "38:5:7" => [7, nil], "38:2:1:2:3" => [[1, 2, 3], nil], "48:2::4:5:6" => [nil, [4, 5, 6]], "38:2:1:2" => [nil, nil], "38:5" => [nil, nil], "38:9:1" => [nil, nil], "38;5;1;42" => [1, 2], "38;2;1;2;3;42" => [[1, 2, 3], 2],
     "38:5:1;42" => [1, 2], "38;42" => [nil, 2], "38;9;42" => [nil, 2], "38" => [nil, nil], "38;5" => [nil, nil], "38;2;1;2" => [nil, nil], "31;98;108" => [1, nil]}.each do |parameters, expected|
      assert_equal expected, colors.call(parameters), parameters
    end
  end

  def test_the_same_parameters_after_different_text
    @vt.feed("\e[1mA\e[31mB\e[mC\e[31mD\e[1mE\e[mF\e]8;;https://a.example\a\e[1mG\e]8;;\a\e[1mH")
    assert_equal [[nil, {bold: true}, nil], [1, {bold: true}, nil], [nil, {}, nil], [1, {}, nil], [1, {bold: true}, nil], [nil, {}, nil], [nil, {bold: true}, "https://a.example"], [nil, {bold: true}, nil]],
      @grid[0].first(8).map { |cell| [cell.foreground, cell.attributes, cell.hyperlink] }
  end

  def test_reports
    {"\e[5n" => ["\e[0n"], "\e[6n" => ["\e[1;1R"], "\e[3;4H\e[6n" => ["\e[3;4R"], "\e[?6n" => ["\e[?1;1R"], "\e[2;4r\e[?69h\e[3;9s\e[?6h\e[2;2H\e[6n\e[?6n" => ["\e[2;2R", "\e[?2;2R"], "\e[7n\e[?5n\e[0n" => [],
     "\e[c\e[0c\e[1c" => ["\e[?1;2c"] * 2, "\e[>c\e[>0c\e[>1c\e[=c" => ["\e[>0;1;0c"] * 2, "\e[18t" => ["\e[8;4;20t"], "\e[2;t\e[14t" => [], "\e]2;secret\a\e[21t" => ["\e]l\e\\"],
     "\e[4$p\e[4h\e[4$p\e[20$p\e[7$p\e[?4$p" => ["\e[4;2$y", "\e[4;1$y", "\e[20;2$y", "\e[7;0$y", "\e[?4;0$y"], "\e[?7$p\e[?25$p\e[?1$p\e[?1h\e[?1$p" => ["\e[?7;1$y", "\e[?25;1$y", "\e[?1;2$y", "\e[?1;1$y"],
     "\eP$qr\e\\\e[2;3r\eP$qr\e\\" => ["\eP1$r1;4r\e\\", "\eP1$r2;3r\e\\"], "\eP$qs\e\\\e[?69h\eP$qs\e\\" => ["\eP0$r\e\\", "\eP1$r1;20s\e\\"], "\eP$qx\e\\\ePm\e\\" => ["\eP0$r\e\\"],
     "\eP$q q\e\\" => ["\eP1$r0 q\e\\"], "\e[1;2;3;5;7;8;9m\eP$qm\e\\" => ["\eP1$r0;1;2;3;5;7;8;9m\e\\"], "\e[4;31;42m\eP$qm\e\\" => ["\eP1$r0;4;38:5:1;48:5:2m\e\\"], "\e[21m\eP$qm\e\\" => ["\eP1$r0;4:2m\e\\"]}.each do |bytes, expected|
      setup
      assert_equal expected, replies(bytes), bytes.inspect
    end
  end

  def test_replies_go_to_the_block
    received = []
    vt = Tarazed::VT.new(@grid) { |bytes| received << bytes }
    assert_same vt, vt.feed("\e[5n")
    assert_equal [["\e[0n"], []], [received, vt.replies]
  end

  def test_modes_can_be_saved
    names = [1, 7, 25, 1000, 2004]
    state = -> { names.map { |mode| !!@vt.modes[mode] } }
    before = state.call
    assert_equal [false, true, true, false, false], before
    @vt.feed("\e[?1;7;25;1000;2004s\e[?1;1000;2004h\e[?7;25l")
    assert_equal [[true, false, false, true, true], false, false], [state.call, @grid.autowrap, @grid.cursor_visible]
    @vt.feed("\e[?7r")
    assert_equal [true, true, false, true, true], state.call
    @vt.feed("\e[?1;7;25;1000;2004r")
    assert_equal [before, true, true], [state.call, @grid.autowrap, @grid.cursor_visible]
    @vt.feed("\e[?1002r\e[?9999s\e[?9999h\e[?9999r")
    assert_equal before, state.call
    @vt.feed("\e[?1h\e[4h\ec")
    assert_equal [before, false], [state.call, @grid.insert_mode]
    @vt.feed("\e[?1000h\e[?1002h\e[?1000l")
    assert_equal [false, true], [@vt.modes[1000], @vt.modes[1002]]
    @vt.feed("\e=")
    assert @vt.modes[:keypad]
    @vt.feed("\e>")
    refute @vt.modes[:keypad]
    @vt.feed("\e=\e[?1h\e[!p")
    assert_equal [false, false], [@vt.modes[:keypad], @vt.modes[1]]
  end

  def test_titles
    titles = ->(bytes) { @vt.feed(bytes); @vt.title }
    {"\e]2;a\a" => "a", "\e]0;b\e\\" => "b", "\e]1;icon\a" => "b", "\e[22t\e]2;c\a" => "c", "\e[23t" => "b", "\e[23t\e[23;0t" => "b", "\e[22;0t\e]2;d\a\e[23;1t" => "d", "\e[23;2t" => "b", "\e[22;1t\e]2;e\a\e[23t" => "e", "\e]2;x;y\a" => "x;y", "\e]2\a" => "x;y",
     "\e]2;\xff日\a".b => "\ufffd日"}.each { |bytes, title| assert_equal title, titles.call(bytes), bytes.inspect }
    # Only the last saved titles come back.
    50.times { |index| @vt.feed("\e]2;#{index}\a\e[22t") }
    kept = Array.new(60) { titles.call("\e[23t") }.uniq
    assert_equal (0..49).to_a.last(kept.length).reverse.map(&:to_s), kept
    assert_operator kept.length, :<, 50
  end

  def test_strings_of_several_bytes
    ["é", "あ", "\u{1f600}", "ߜ", "\u071c", "℀", "\u{1fbc5}"].each do |text|
      [["\e]2;", "\a"], ["\e]2;", "\e\\"], ["\x9d2;".b, "\x9c".b]].each do |start, finish|
        setup
        @vt.feed(start.b + text.b + text.b + finish.b + "x")
        assert_equal ["#{text}#{text}", "x"], [@vt.title, @grid.lines.first], text.inspect
      end
    end
    @vt.feed("\e]2;a\e]2;b\ay")
    assert_equal ["b", "xy"], [@vt.title, @grid.lines.first]
    @vt.feed("\e]2;#{"z" * 16_382}\a")
    assert_equal 16_382, @vt.title.length
    @vt.feed("\e]2;#{"y" * 16_383}\az")
    assert_equal ["z" * 16_382, "xyz"], [@vt.title, @grid.lines.first]
  end

  def test_characters_of_utf_8
    {"\u00a0" => "", "¡" => "¡", "߿" => "߿", "ࠀ" => "ࠀ", "\u2fff" => "\u2fff", "\u3001" => "\u3001", "\uffee" => "\uffee", "\u{10000}" => "\u{10000}", "\u{1f980}" => "\u{1f980}", "\u{20000}" => "\u{20000}", "\u0085a" => "a", "\u009fa" => "a",
     "\xffa" => "\ufffda", "\xc0a" => "\ufffda", "\xe3\x81a" => "\ufffd", "\xf5a" => "\ufffda", "\xe0\x80\x80" => "\ufffd", "\xed\xa0\x80" => "\ufffd", "\xa0a" => "\ufffda", "\xc1a" => "\ufffda"}.each do |bytes, start|
      setup
      @vt.feed(bytes.b)
      assert_equal start.b, @grid.lines.first.b[0, start.bytesize], bytes.b.inspect
      setup
      bytes.b.each_char { |byte| @vt.feed(byte) }
      assert_equal start.b, @grid.lines.first.b[0, start.bytesize], bytes.b.inspect
    end
  end

  def test_bells_and_line_feed_mode
    @vt.feed("\a\a\e]2;t\a")
    assert_equal 2, @vt.bell_count
    @vt.feed("ab\n\e[20hcd\ne\vf\fg")
    assert_equal ["ab", "  cd", "e", "f"], @grid.scrollback.map { |row| row.map(&:text).join.rstrip } + @grid.lines.first(3)
  end

  def test_working_directories
    {"file:///a" => "/a", "file:///a%20b/%E6%97%A5" => "/a b/日", "http:///x" => nil, "file://" => nil, "/a" => nil, "file:///a%0ab" => nil, "file:///a%7f" => nil, "file:///%FF" => nil, "file://a b/x" => nil}.each do |payload, path|
      setup
      @vt.feed("\e]7;#{payload}\a")
      path ? assert_equal(path, @vt.cwd, payload) : assert_nil(@vt.cwd, payload)
    end
    @vt.feed("\e]7;file:///\xff\a".b)
    assert_nil @vt.cwd
    skip "a host names a share on Windows" if Gem.win_platform?
    @vt.feed("\e]7;file://host.example/a\a")
    assert_equal "/a", @vt.cwd
  end
end
