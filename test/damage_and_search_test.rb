# frozen_string_literal: true

require_relative "test_helper"

class DamageAndSearchTest < Minitest::Test
  def test_damage_tracks_changed_rows_and_can_be_cleared
    grid = Tarazed::Grid.new(columns: 8, rows: 3, scrollback: 2)
    assert_equal 0..2, grid.damage
    grid.clear_damage
    refute grid.damage

    grid.put("a")
    assert_equal 0..0, grid.damage
    assert_equal [0], grid.damage_rows
    grid.clear_damage
    refute grid.damage
  end

  def test_synchronized_output_and_focus_notifications
    vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 8, rows: 3))
    vt.feed("\e[?2026h\e[?1004h")
    assert vt.synchronized?
    assert vt.grid.synchronized?
    assert_equal "\e[I", vt.focus(active: true)
    assert_equal "\e[O", vt.focus(active: false)
    vt.feed("\e[?2026l")
    refute vt.synchronized?
    refute vt.grid.synchronized?
  end

  def test_scrollback_search_supports_literals_and_regex
    grid = Tarazed::Grid.new(columns: 6, rows: 2, scrollback: 5)
    vt = Tarazed::VT.new(grid)
    vt.feed("first\r\nsecond\r\nthird")
    assert_equal ["first"], grid.search("first").map { |result| result[:text] }
    assert_equal ["second"], grid.search("sec.*", regex: true).map { |result| result[:text] }
  end

  def test_what_a_search_returns
    grid = Tarazed::Grid.new(columns: 20, rows: 2, scrollback: 5)
    Tarazed::VT.new(grid).feed("one two\r\nbtwo\r\ncafe\u0301 two")
    assert_equal [{index: 0, text: "one two", range: 4...7}, {index: 1, text: "btwo", range: 1...4}, {index: 2, text: "cafe\u0301 two", range: 5...8}], grid.search("two")
    assert_equal [{index: 0, text: "btwo", range: 1...4}], grid.search("two", history: false).first(1)
    assert_equal [{index: 1, text: "btwo", range: 0...2}], grid.search("^b.", regex: true)
    assert_equal [1, 0, 0, 1], [grid.search("caf\u00e9").length, grid.search("caf\u00e9", normalize: false).length, grid.search("^caf\u00e9", regex: true, normalize: false).length, grid.search("cafe\u0301", normalize: false).length]
    assert_raises(ArgumentError) { grid.search("(", regex: true) }
    assert_equal ["one two"], grid.scrollback.search("two").map { |result| result[:text] }
  end

  def test_the_scrollback_is_a_list_of_rows
    grid = Tarazed::Grid.new(columns: 4, rows: 1, scrollback: 2)
    Tarazed::VT.new(grid).feed("a\r\nb\r\nc\r\nd")
    rows = grid.scrollback
    text = ->(row) { row.map(&:text).join.rstrip }
    assert_equal [%w[b c], "c", nil, 2, 3], [rows.each.map(&text), text.call(rows[1]), rows[2], rows.size, rows.total]
    rows.clear
    assert_equal [0, 3], [rows.length, rows.total]
    empty = Tarazed::Scrollback.new(0)
    empty.push([])
    assert_equal [0, 1], [empty.length, empty.total]
  end
end
