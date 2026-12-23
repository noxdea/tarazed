# frozen_string_literal: true

require_relative "test_helper"

class ReplyInjectionTest < Minitest::Test
  def setup
    @vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 40, rows: 4))
  end

  def test_title_report_does_not_echo_program_output
    @vt.feed("\e]2;\rtouch pwned\r\a\e[21t")

    assert_equal ["\e]l\e\\"], @vt.replies
  end

  def test_rejected_status_request_does_not_echo_program_output
    @vt.feed("\eP$q\rtouch pwned\r\e\\")

    assert_equal ["\eP0$r\e\\"], @vt.replies
  end

  def test_paste_cannot_reassemble_the_end_marker
    @vt.feed("\e[?2004h")

    ["\e[201~", "\e[20\e[201~1~", "\e\e[201~[201~", "\e[2\e[20\e[201~1~01~"].each do |hostile|
      pasted = @vt.paste("a#{hostile}b")
      assert_equal pasted.length - "\e[201~".length, pasted.index("\e[201~"), hostile.inspect
    end
    assert_equal "\e[200~日\xFF\e[201~", @vt.paste("日\xFF")
  end
end
