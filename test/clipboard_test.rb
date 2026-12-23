# frozen_string_literal: true

require_relative "test_helper"

class ClipboardTest < Minitest::Test
  def setup
    @vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 40, rows: 4))
    @copied = []
  end

  def copy(text, target: "c") = @vt.feed("\e]52;#{target};#{[text].pack("m0")}\a")

  def test_copies_only_after_the_application_allows_it
    copy("ignored")
    @vt.on_clipboard = ->(text) { @copied << text }
    copy("日本語\nsecond")
    copy("selection", target: "")

    assert_equal ["日本語\nsecond", "selection"], @copied
    assert_equal ["", "", "", ""], @vt.grid.lines
  end

  def test_never_answers_a_request_to_read
    @vt.on_clipboard = ->(text) { @copied << text }
    ["c;?", ";?", "c;", "c", "p;?;?", "c;QUJD?"].each { |payload| @vt.feed("\e]52;#{payload}\a\e]52;#{payload}\e\\") }

    assert_empty @vt.replies
    assert_empty @copied
  end

  def test_ignores_binary_and_oversized_content
    @vt.on_clipboard = ->(text) { @copied << text }
    copy("\xFF\xFE")
    copy("a" * 20_000)
    copy("a" * 12_000)

    assert_equal [12_000], @copied.map(&:length)
  end
end
