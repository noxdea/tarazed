# frozen_string_literal: true

require_relative "test_helper"

class ColorTest < Minitest::Test
  def setup
    @grid = Tarazed::Grid.new(columns: 20, rows: 3)
    @vt = Tarazed::VT.new(@grid)
  end

  def test_programs_learn_the_theme
    @vt.feed("\e]11;?\a\e]4;1;?\a")
    assert_empty @vt.replies, "nothing is known without a theme"

    @vt.theme = {foreground: [0, 0, 0], background: [255, 250, 1], 1 => [1, 2, 3]}
    @vt.feed("\e]10;?;?\a\e]12;?\a\e]4;1;?;196;?;256;?\e\\")
    assert_equal ["\e]10;rgb:0000/0000/0000\e\\", "\e]11;rgb:ffff/fafa/0101\e\\", "\e]4;1;rgb:0101/0202/0303\e\\",
      "\e]4;196;rgb:ffff/0000/0000\e\\"], @vt.replies
  end

  def test_programs_change_and_reset_colors
    @vt.theme = {background: [0, 0, 0]}
    @grid.clear_damage
    @vt.feed("\e]11;#fff\a\e]4;0;rgb:f/80/0000;7;#102030\a")
    assert_equal [[240, 240, 240], [255, 128, 0], [16, 32, 48]], [@vt.color(:background), @vt.color(0), @vt.color(7)]
    assert_equal [0, 1, 2], @grid.damage_rows
    @vt.feed("\e]111\a\e]104;0\a")
    assert_equal [[0, 0, 0], [0, 0, 0], [16, 32, 48]], [@vt.color(:background), @vt.color(0), @vt.color(7)]
    @vt.feed("\e]104\a")
    assert_equal [229, 229, 229], @vt.color(7)
    @vt.feed("\e]12;#010203\a\ec")
    assert_nil @vt.color(:cursor)
  end

  def test_other_values_are_ignored
    @vt.theme = {background: [0, 0, 0]}
    ["11;red", "11;#ff", "11;rgb:1/2", "11;rgb:12345/0/0", "4;1", "4;x;#fff", "4;999;#fff", "4;-1;#fff", "4;;", "104;x", "13;#fff"].each do |text|
      @vt.feed("\e]#{text}\a")
    end
    assert_equal [0, 0, 0], @vt.color(:background)
    assert_equal [205, 0, 0], @vt.color(1)
    assert_nil @vt.color(256)
    assert_empty @vt.replies
  end

  def test_programs_learn_of_a_new_theme
    @vt.feed("\e[?996n")
    @vt.theme = {background: [20, 20, 40]}
    assert_empty @vt.replies
    @vt.feed("\e[?996n\e[?2031h")
    @vt.theme = {background: [250, 240, 200]}
    assert_equal ["\e[?997;1n", "\e[?997;2n"], @vt.replies
  end

  def test_an_invalid_theme_is_rejected
    [{back: [0, 0, 0]}, {background: "#000"}, {0 => [0, 0]}, {0 => [0, 0, 256]}].each do |theme|
      assert_raises(ArgumentError) { @vt.theme = theme }
    end
  end
end
