# frozen_string_literal: true

require_relative "test_helper"

class KeyboardProtocolTest < Minitest::Test
  def setup
    @vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 40, rows: 4))
  end

  def key(name, **modifiers) = @vt.key(name, **modifiers)

  def test_requested_keys_are_unambiguous
    @vt.feed("\e[?1h\e[>1u")

    assert_equal ["\e[27u", "\e[13;2u", "\e[105;5u", "\e[97;3u", "\e[97;6u", "\e[32;5u", "\e[9;2u", "\e[127;5u"],
      [key("escape"), key("enter", shift: true), key("i", control: true), key("a", alt: true),
        key("A", shift: true, control: true), key(" ", control: true), key("tab", shift: true), key("backspace", control: true)]
    assert_equal ["\e[A", "\e[1;5A", "\e[P", "\e[13~", "\e[13;2~", "\e[15~"],
      [key("up"), key("up", control: true), key("f1"), key("f3"), key("f3", shift: true), key("f5")]
  end

  def test_keys_that_type_text_and_the_default_encoding_stay
    plain = -> { [key("enter"), key("tab"), key("backspace"), key("a"), key("A", shift: true), key("é"), key("pasted text")] }
    before = plain.call
    @vt.feed("\e[>1u")

    assert_equal ["\r", "\t", "\x7f", "a", "A", "é", "pasted text"], before
    assert_equal before, plain.call
    @vt.feed("\e[<u")
    assert_equal ["\e", "\r", "\t"], [key("escape"), key("enter", shift: true), key("i", control: true)]
  end

  def test_reports_only_the_supported_flag
    @vt.feed("\e[?u\e[>31u\e[?u\e[=1;3u\e[?u\e[=1;2u\e[?u\e[=0u\e[?u\e[<9u\e[?u\ec\e[?u")

    assert_equal %w[0 1 0 1 0 0 0].map { |flags| "\e[?#{flags}u" }, @vt.replies
  end

  def test_screens_and_commands_do_not_leak_keys_to_the_shell
    @vt.feed("\e[?1049h\e[>1u")
    assert_predicate @vt, :disambiguate_keys?
    @vt.feed("\e[?1049l")
    refute_predicate @vt, :disambiguate_keys?

    @vt.feed("\e]133;A\a$ \e]133;B\acrash\e]133;C\a\e[>1u")
    assert_predicate @vt, :disambiguate_keys?
    @vt.feed("\e]133;D;1\a")
    refute_predicate @vt, :disambiguate_keys?
  end

  def test_the_stack_is_bounded
    @vt.feed("\e[>1u" * 10_000 + "\e[<16u")

    refute_predicate @vt, :disambiguate_keys?
  end
end
