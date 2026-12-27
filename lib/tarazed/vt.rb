# frozen_string_literal: true

require "uri"

module Tarazed
  class VT
    DEC_GRAPHICS = {"`" => "◆", "a" => "▒", "b" => "␉", "c" => "␌", "d" => "␍", "e" => "␊",
      "f" => "°", "g" => "±", "h" => "␤", "i" => "␋", "j" => "┘", "k" => "┐",
      "l" => "┌", "m" => "└", "n" => "┼", "o" => "⎺", "p" => "⎻", "q" => "─", "r" => "⎼", "s" => "⎽",
      "t" => "├", "u" => "┤", "v" => "┴", "w" => "┬", "x" => "│", "y" => "≤", "z" => "≥", "{" => "π",
      "|" => "≠", "}" => "£", "~" => "·"}.freeze
    CSI_SEQUENCE = /\A([<-?]?)([0-9:;]*)([ -\/]*)\z/n
    # Onigmo scans this about ten times faster than the equivalent negated class.
    UNPRINTABLE = /[\x00-\x1f\x7f-\xff]/n
    # Characters that take two cells and never join the one before: CJK punctuation, kana, Han, Hangul, and full-width forms.
    WIDE_RUN = /\G(?:\xe3(?:\x80[\x80-\xa9]|\x81[\x81-\xbf]|\x82[\x80-\x96\x9d-\xbf]|[\x83\x90-\xbf][\x80-\xbf])|
      \xe4[\x80-\xb6\xb8-\xbf][\x80-\xbf]|[\xe5-\xe9\xeb\xec][\x80-\xbf]{2}|\xea[\xb0-\xbf][\x80-\xbf]|
      \xed(?:[\x80-\x9d][\x80-\xbf]|\x9e[\x80-\xa3])|\xef(?:\xbc[\x81-\xbf]|\xbd[\x80-\xa0]))+/nx
    # The same with one cell: Latin and Cyrillic letters, box drawing, and blocks.
    NARROW_RUN = /\G(?:\xc3[\x80-\xbf]|[\xc4\xc5\xd0\xd1][\x80-\xbf]|\xe2(?:[\x94\x95][\x80-\xbf]|\x96[\x80-\x9f]))+/n
    COMPLETE_CSI = /\G\e\[([<-?]?)([0-9:;]{0,64})([ -\/]{0,2})([@-~])/n
    # DECRQM answers "not recognized" for everything else, which makes programs skip the feature.
    ANSI_MODES = [4, 20].freeze
    PRIVATE_MODES = [1, 6, 7, 25, 47, 69, 1000, 1002, 1003, 1004, 1006, 1047, 1048, 1049, 2004, 2026, 2031].freeze
    CURSOR_SHAPES = [:block, :underline, :bar].freeze
    SGR_FLAGS = {bold: 1, dim: 2, italic: 3, blink: 5, inverse: 7, hidden: 8, strikethrough: 9}.freeze
    KEYBOARD_STACK_LIMIT = 16
    TITLE_STACK_LIMIT = 10
    DYNAMIC_COLORS = {10 => :foreground, 11 => :background, 12 => :cursor}.freeze
    private_constant :KEYBOARD_STACK_LIMIT, :TITLE_STACK_LIMIT, :DYNAMIC_COLORS, :CURSOR_SHAPES, :SGR_FLAGS, :CSI_SEQUENCE, :COMPLETE_CSI, :UNPRINTABLE, :WIDE_RUN, :NARROW_RUN, :ANSI_MODES, :PRIVATE_MODES

    attr_reader :grid, :title, :cwd, :modes, :replies, :bell_count

    # Called with the text that a program copies through OSC 52. Without it, the terminal ignores such requests.
    attr_accessor :on_clipboard

    # The colors that the renderer draws with. Without them, the terminal does not answer programs that ask.
    def theme = @palette.theme

    def theme=(colors)
      @palette.theme = colors
      report_scheme if modes[2031]
      grid.mark_all_damage
    end

    # The current [red, green, blue] of 0 to 255, :foreground, :background, or :cursor, which programs can change.
    def color(name) = @palette[name]

    def initialize(grid = Grid.new, command_limit: 1_000, on_command: nil, &reply)
      unless command_limit.is_a?(Integer) && command_limit >= 0
        raise ArgumentError, "command history limit must be a nonnegative integer"
      end

      @grid = grid
      @reply = reply
      @on_command = on_command
      @command_limit = command_limit
      @commands = []
      @next_command_id = 1
      @replies = []
      @input = +"".b
      @state = :ground
      @sequence = +"".b
      @modes = {7 => true, 25 => true}
      @charsets = [:ascii, :ascii]
      @charset = 0
      @bell_count = 0
      @palette = Palette.new
      @titles = []
      @saved_modes = {}
      reset_keyboard
    end

    def commands = @commands.dup.freeze

    # Resizes the grid and keeps the commands on their rows.
    def resize(columns:, rows:)
      pending = @pending_command
      moved = grid.resize(columns: columns, rows: rows, fixed_row: (pending[:prompt_row] if pending && !pending[:started_at]))
      @commands.map! do |command|
        range = command.output_range
        command.with(prompt_row: moved.call(command.prompt_row),
          output_range: range && (moved.call(range.begin)..moved.call(range.end)).freeze)
      end
      return unless pending

      %i[prompt_row output_start].each { |key| pending[key] = moved.call(pending[key]) if pending[key] }
      pending[:input_start] = [pending[:input_start][0], moved.call(pending[:input_start][1])] if pending[:input_start]
    end
    def clear_commands
      @commands.clear
      @pending_command = nil
      self
    end

    # The parser retains incomplete UTF-8 and control sequences between reads.
    def feed(bytes)
      @input << bytes.b
      index = 0
      while index < @input.bytesize
        byte = @input.getbyte(index)
        if @state == :ground && @charsets[@charset] == :ascii && byte.between?(0x20, 0x7e)
          finish = @input.index(UNPRINTABLE, index) || @input.bytesize
          grid.put_ascii(@input.byteslice(index...finish))
          @last_printed = @input.getbyte(finish - 1).chr
          index = finish
          next
        end
        if @state == :ground && byte == 0x1b && (match = COMPLETE_CSI.match(@input, index))
          csi(match[4], match[1], match[2], match[3])
          index += match[0].bytesize
          next
        end
        if @state == :ground && byte >= 0xa0
          if (match = (byte < 0xe3 ? NARROW_RUN : WIDE_RUN).match(@input, index))
            index = match.end(0)
            chars = match[0].force_encoding(Encoding::UTF_8).chars
            grid.put_run(chars, byte < 0xe3 ? 1 : 2)
            @last_printed = chars.last
            next
          end
          length = if byte.between?(0xc2, 0xdf)
            2
          elsif byte.between?(0xe0, 0xef)
            3
          elsif byte.between?(0xf0, 0xf4)
            4
          else
            1
          end
          break if index + length > @input.bytesize

          char = @input.byteslice(index, length).force_encoding(Encoding::UTF_8)
          unless char.valid_encoding?
            char = "\ufffd"
            length = 1
          end
          # A control character of ISO 8859 has no glyph, and acting on it would let it pass filters that look for escapes.
          print(char) unless byte == 0xc2 && char < "\u00a0"
          index += length
          next
        end
        consume(byte)
        index += 1
      end
      @input = @input.byteslice(index..) || +"".b
      self
    end

    def paste(text)
      return text unless modes[2004]

      # Removing a marker can join the bytes around it into another one, so the second pass disarms what is left.
      text = text.gsub("\e[201~", "").b.gsub(/(?<!\e)\e++(?=\[201~)/n, "").force_encoding(text.encoding)
      "\e[200~#{text}\e[201~"
    end

    def synchronized? = !!modes[2026]

    def focus(active:)
      return "" unless modes[1004]

      active ? "\e[I" : "\e[O"
    end

    def mouse(button:, column:, row:, action: :press, shift: false, alt: false, control: false)
      tracking = [1000, 1002, 1003].find { |mode| modes[mode] }
      return "" unless tracking
      return "" if action == :move && (tracking == 1000 || (tracking == 1002 && button.nil?))

      code = case button
      when :left, 0 then 0
      when :middle, 1 then 1
      when :right, 2 then 2
      when :wheel_up then 64
      when :wheel_down then 65
      when :wheel_left then 66
      when :wheel_right then 67
      else 3
      end
      code |= 32 if action == :move
      code |= 4 if shift
      code |= 8 if alt
      code |= 16 if control
      column = [column + 1, 1].max
      row = [row + 1, 1].max
      if modes[1006]
        "\e[<#{code};#{column};#{row}#{action == :release ? 'm' : 'M'}"
      else
        code = (code & ~3) | 3 if action == :release
        return "" if column > 223 || row > 223

        "\e[M".b + [code + 32, column + 32, row + 32].pack("C3")
      end
    end

    def key(name, shift: false, alt: false, control: false)
      name = name.to_s
      return disambiguated_key(name, shift, alt, control) if disambiguate_keys?

      legacy_key(name, shift, alt, control)
    end

    # True while a program has requested unambiguous keys, as in "CSI > 1 u".
    def disambiguate_keys? = keyboard.last == 1

    private

    def legacy_key(name, shift, alt, control)
      modifier = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (control ? 4 : 0)
      arrows = {"up" => "A", "down" => "B", "right" => "C", "left" => "D", "home" => "H", "end" => "F"}
      if arrows.key?(name)
        return modifier > 1 ? "\e[1;#{modifier}#{arrows[name]}" : "\e#{modes[1] ? 'O' : '['}#{arrows[name]}"
      end
      function = {"insert" => 2, "delete" => 3, "page_up" => 5, "page_down" => 6,
        "f5" => 15, "f6" => 17, "f7" => 18, "f8" => 19, "f9" => 20, "f10" => 21, "f11" => 23, "f12" => 24}
      return "\e[#{function[name]}#{modifier > 1 ? ";#{modifier}" : ''}~" if function.key?(name)

      if /\Af[1-4]\z/.match?(name)
        final = ("P".ord + name[1].to_i - 1).chr
        return modifier > 1 ? "\e[1;#{modifier}#{final}" : "\eO#{final}"
      end
      return "\e[Z" if name == "tab" && shift

      text = {"enter" => "\r", "backspace" => "\x7f", "tab" => "\t", "escape" => "\e"}.fetch(name, name)
      text = (text.upcase.ord & 0x1f).chr if control && text.length == 1 && ("@".."_").cover?(text.upcase)
      text = "\0" if control && text == " "
      alt ? "\e#{text}" : text
    end

    # The "disambiguate escape codes" level of the Kitty keyboard protocol. Keys that type text stay as they are.
    def disambiguated_key(name, shift, alt, control)
      modified = shift || alt || control
      code = {"enter" => 13, "backspace" => 127, "tab" => 9, "escape" => 27}[name]
      if code ? modified || name == "escape" : name.length == 1 && (alt || control)
        modifier = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (control ? 4 : 0)
        return "\e[#{code || name.downcase.ord}#{";#{modifier}" if modified}u"
      end
      # The usual F3 looks like a cursor report.
      return "\e[13#{legacy_key("f5", shift, alt, control).delete_prefix("\e[15")}" if name == "f3"

      legacy_key(name, shift, alt, control).sub(/\A\eO/, "\e[")
    end

    # Each screen has its own stack, so that leaving a full-screen program restores the shell's keys.
    def keyboard = @keyboard[grid.alternate? ? 1 : 0]

    def reset_keyboard
      @keyboard = [[0], [0]]
    end

    def push_keyboard(flags)
      keyboard.shift if keyboard.length == KEYBOARD_STACK_LIMIT
      keyboard.push(flags & 1)
    end

    def pop_keyboard(count)
      keyboard.pop(count)
      keyboard.push(0) if keyboard.empty?
    end

    def set_keyboard(flags, mode)
      keyboard[-1] = {2 => keyboard.last | flags, 3 => keyboard.last & ~flags}.fetch(mode, flags) & 1
    end

    def consume(byte)
      return consume_string(byte) if [:osc, :dcs, :string].include?(@state)

      if byte == 0x1b
        @state = :escape
        @sequence.clear
        return
      elsif [0x18, 0x1a].include?(byte)
        @state = :ground
        return
      elsif byte < 0x20 || byte == 0x7f
        control(byte)
        return
      end
      case @state
      when :ground
        case byte
        when 0x9b then start_sequence(:csi)
        when 0x9d then start_sequence(:osc)
        when 0x90 then start_sequence(:dcs)
        when 0x84 then grid.linefeed
        when 0x85 then grid.carriage_return; grid.linefeed
        when 0x8d then grid.reverse_index
        else print(byte.chr) if byte < 0x80
        end
      when :escape
        case byte.chr
        when "[" then start_sequence(:csi)
        when "]" then start_sequence(:osc)
        when "P" then start_sequence(:dcs)
        when "_", "^", "X" then start_sequence(:string)
        when " ".."/" then @state = :escape_intermediate; @sequence << byte
        else
          escape(byte.chr)
          @state = :ground
        end
      when :escape_intermediate
        if byte < 0x30
          @sequence << byte if @sequence.bytesize < 16
          return
        end
        case @sequence
        when "#" then grid.alignment_test if byte == "8".ord
        when /\A[()]/n
          @charsets[@sequence.start_with?("(") ? 0 : 1] = @sequence.bytesize == 1 && byte == 0x30 ? :graphics : :ascii
        end
        @state = :ground
      when :csi
        if byte.between?(0x40, 0x7e)
          match = CSI_SEQUENCE.match(@sequence)
          csi(byte.chr, *match.captures) if match
          @state = :ground
        elsif @sequence.bytesize < 1024 && byte.between?(0x20, 0x3f)
          @sequence << byte
        else
          @state = :csi_ignore
        end
      when :csi_ignore
        @state = :ground if byte.between?(0x40, 0x7e)
      end
    end

    def start_sequence(state)
      @state = state
      @sequence = +"".b
      @string_escape = @string_overflow = false
      @string_utf8_remaining = 0
    end

    def consume_string(byte)
      if @string_escape && byte != 0x5c
        # Only ESC \ ends a string. Any other escape abandons it and starts a new sequence.
        @string_escape = false
        @state = :escape
        @sequence = +"".b
        return consume(byte)
      end
      if @string_utf8_remaining.positive? && byte.between?(0x80, 0xbf)
        @string_utf8_remaining -= 1
        append_string(byte)
        return
      end
      @string_utf8_remaining = if byte.between?(0xc2, 0xdf)
        1
      elsif byte.between?(0xe0, 0xef)
        2
      elsif byte.between?(0xf0, 0xf4)
        3
      else
        0
      end
      if byte == 0x9c || (@string_escape && byte == 0x5c) || (byte == 7 && @state == :osc)
        unless @string_overflow
          osc(@sequence) if @state == :osc
          dcs(@sequence) if @state == :dcs
        end
        @state = :ground
        @string_escape = false
      elsif [0x18, 0x1a].include?(byte)
        @state = :ground
      elsif byte == 0x1b
        @string_escape = true
      elsif byte >= 0x20 || @state != :osc
        append_string(byte)
      end
    end

    def append_string(byte)
      @sequence.bytesize < 16_384 ? @sequence << byte : @string_overflow = true
    end

    def control(byte)
      case byte
      when 7 then @bell_count += 1
      when 8 then grid.backspace
      when 9 then grid.tab
      when 10, 11, 12 then grid.linefeed; grid.carriage_return if modes[20]
      when 13 then grid.carriage_return
      when 14 then @charset = 1
      when 15 then @charset = 0
      end
    end

    def escape(char)
      case char
      when "7" then save_cursor
      when "8" then restore_cursor
      when "D" then grid.linefeed
      when "E" then grid.carriage_return; grid.linefeed
      when "M" then grid.reverse_index
      when "6" then grid.back_index
      when "9" then grid.forward_index
      when "H" then grid.tab_set
      when "=" then @modes[:keypad] = true
      when ">" then @modes[:keypad] = false
      when "c"
        grid.reset
        @modes = {7 => true, 25 => true}
        @charsets = [:ascii, :ascii]
        @charset = 0
        @saved_charsets = nil
        @titles.clear
        @saved_modes.clear
        reset_colors
        reset_keyboard
      end
    end

    def save_cursor
      @saved_charsets = [@charsets.dup, @charset]
      grid.save_cursor
    end

    def restore_cursor
      charsets, @charset = @saved_charsets || [[:ascii, :ascii], 0]
      @charsets = charsets.dup
      grid.restore_cursor
    end

    def print(char)
      char = DEC_GRAPHICS.fetch(char, char) if @charsets[@charset] == :graphics
      grid.put(char)
      @last_printed = char
    end

    def csi(final, prefix, parameters, intermediates)
      return grid.change_style(parameters) { sgr(parameters) } if final == "m" && prefix.empty? && intermediates.empty?

      values = parameters.split(";", -1).map { |value| value.empty? ? 0 : value.to_i.clamp(0, 1_000_000) }
      values = [0] if values.empty?
      return csi_intermediate(final, prefix, intermediates, values) unless intermediates.empty?
      return csi_private(final, prefix, values) unless prefix.empty?

      amount = values.first.zero? ? 1 : values.first
      case final
      when "A" then grid.move_vertical(-amount)
      when "B" then grid.move_vertical(amount)
      when "e" then grid.move(y: grid.cursor_y + amount)
      when "C" then grid.move_horizontal(amount)
      when "a" then grid.move(x: grid.cursor_x + amount)
      when "D" then grid.move_horizontal(-amount)
      when "E" then grid.move_vertical(amount); grid.carriage_return
      when "F" then grid.move_vertical(-amount); grid.carriage_return
      when "G", "`" then grid.move(x: amount - 1 + (grid.origin_mode ? grid.scroll_left : 0))
      when "H", "f" then grid.position(amount, values[1].to_i.zero? ? 1 : values[1])
      when "d" then grid.move(y: amount - 1 + (grid.origin_mode ? grid.scroll_top : 0))
      when "I" then grid.tab([amount, grid.columns].min)
      when "Z" then grid.tab([amount, grid.columns].min, backward: true)
      when "J" then grid.erase_display(values.first)
      when "K" then grid.erase_line(values.first)
      when "L" then grid.insert_lines(amount)
      when "M" then grid.delete_lines(amount)
      when "P" then grid.delete_characters(amount)
      when "@" then grid.insert_characters(amount)
      when "X" then grid.erase_characters(amount)
      when "S" then grid.scroll_up(amount)
      when "T" then grid.scroll_down(amount) unless values.length > 1
      when "r" then grid.margins(amount, values[1].to_i.zero? ? grid.rows : values[1])
      when "s"
        # Without a second meaning of its own, the sequence that sets the side margins saves the cursor.
        modes[69] ? grid.side_margins(amount, values[1].to_i.zero? ? grid.columns : values[1]) : save_cursor
      when "u" then restore_cursor
      when "g" then grid.tab_clear(all: values.first == 3)
      when "h", "l" then values.each { |mode| set_ansi_mode(mode, final == "h") }
      when "b"
        [amount, grid.columns * grid.rows].min.times { grid.put(@last_printed) } if @last_printed
      when "n"
        emit("\e[0n") if values.first == 5
        emit("\e[#{cursor_report}R") if values.first == 6
      when "c"
        emit("\e[?1;2c") if values == [0]
      when "t"
        emit("\e[8;#{grid.rows};#{grid.columns}t") if values.first == 18
        # The title comes from program output. Echoing it would let a printed file type into the shell.
        emit("\e]l\e\\") if values.first == 21
        # Icon names (1) are not kept, so they have nothing to save.
        if values.first == 22 && values[1] != 1
          @titles.shift if @titles.length == TITLE_STACK_LIMIT
          @titles << title
        elsif values.first == 23 && values[1] != 1 && !@titles.empty?
          @title = @titles.pop
        end
      end
    end

    def csi_private(final, prefix, values)
      case prefix + final
      when "?J" then grid.erase_display(values.first)
      when "?K" then grid.erase_line(values.first)
      when "?h", "?l" then values.each { |mode| set_private_mode(mode, final == "h") }
      when "?s" then (values & PRIVATE_MODES).each { |mode| @saved_modes[mode] = !!modes[mode] }
      when "?r"
        (values & @saved_modes.keys).each do |mode|
          set_private_mode(mode, @saved_modes[mode]) unless !!modes[mode] == @saved_modes[mode]
        end
      when "?n"
        emit("\e[?#{cursor_report}R") if values.first == 6
        report_scheme if values.first == 996
      when ">c" then emit("\e[>0;1;0c") if values == [0]
      when "?u" then emit("\e[?#{keyboard.last}u")
      when ">u" then push_keyboard(values.first)
      when "<u" then pop_keyboard([values.first, 1].max)
      when "=u" then set_keyboard(values.first, values[1].to_i)
      end
    end

    def csi_intermediate(final, prefix, intermediates, values)
      case prefix + intermediates + final
      when "!p" then soft_reset
      when " q" then set_cursor_style(values.first)
      when "'}" then grid.insert_columns([values.first, 1].max)
      when "'~" then grid.delete_columns([values.first, 1].max)
      when "$p" then emit("\e[#{values.first};#{mode_state(values.first, ANSI_MODES)}$y")
      when "?$p" then emit("\e[?#{values.first};#{mode_state(values.first, PRIVATE_MODES)}$y")
      end
    end

    # DECSCUSR numbers the shapes in blinking and steady pairs. Zero returns to the application's own style.
    def set_cursor_style(style)
      return unless style <= 6

      grid.cursor_shape = style.zero? ? nil : CURSOR_SHAPES[(style - 1) / 2]
      grid.cursor_blink = style.zero? ? nil : style.odd?
    end

    def cursor_style_report
      return "0 q" unless grid.cursor_shape

      "#{CURSOR_SHAPES.index(grid.cursor_shape) * 2 + (grid.cursor_blink ? 1 : 2)} q"
    end

    def sgr_report
      attributes = grid.attributes
      underline = attributes[:underline]
      codes = ["0"] + SGR_FLAGS.filter_map { |name, code| code.to_s if attributes[name] }
      codes << (underline == 1 ? "4" : "4:#{underline}") if underline
      codes << color_report(grid.foreground, 38) << color_report(grid.background, 48)
      codes << color_report(attributes[:underline_color], 58)
      "#{codes.compact.join(";")}m"
    end

    def color_report(color, code)
      case color
      when Array then "#{code}:2::#{color.join(":")}"
      when Integer then "#{code}:5:#{color}"
      end
    end

    def mode_state(mode, supported)
      # Text always advances by grapheme cluster, which mode 2027 asks for.
      return 3 if mode == 2027
      return 0 unless supported.include?(mode)

      modes[mode] ? 1 : 2
    end

    def cursor_report
      "#{grid.cursor_y + 1 - (grid.origin_mode ? grid.scroll_top : 0)};" \
        "#{grid.cursor_x + 1 - (grid.origin_mode ? grid.scroll_left : 0)}"
    end

    def soft_reset
      grid.soft_reset
      @modes = @modes.merge(1 => false, 4 => false, 7 => true, 25 => true, 69 => false, :keypad => false)
      @charsets = [:ascii, :ascii]
      @charset = 0
      @saved_charsets = nil
    end

    def set_ansi_mode(mode, enabled)
      return unless ANSI_MODES.include?(mode)

      @modes[mode] = enabled
      grid.insert_mode = enabled if mode == 4
    end

    def set_private_mode(mode, enabled)
      @modes[mode] = enabled unless ANSI_MODES.include?(mode)
      case mode
      when 6 then grid.origin_mode = enabled; grid.position(1, 1)
      when 7 then grid.autowrap = enabled
      when 25 then grid.cursor_visible = enabled
      when 69 then grid.reset_side_margins
      when 47, 1047 then grid.alternate(enabled, save: false)
      when 1048 then enabled ? save_cursor : restore_cursor
      when 1049 then grid.alternate(enabled)
      when 1000, 1002, 1003
        [1000, 1002, 1003].each { |other| @modes[other] = false unless other == mode } if enabled
      when 1004
        # Focus reporting is emitted by #focus when the host window changes.
      when 2026
        grid.synchronized = enabled
      end
    end

    def sgr(parameters)
      groups = parameters.empty? ? ["0"] : parameters.split(";", -1)
      attributes = grid.attributes.dup
      index = 0
      while index < groups.length
        parts = groups[index].split(":", -1)
        value = parts.first.to_i
        case value
        when 0 then attributes.clear; grid.foreground = grid.background = nil
        when 1 then attributes[:bold] = true
        when 2 then attributes[:dim] = true
        when 3 then attributes[:italic] = true
        when 4
          style = parts[1] ? parts[1].to_i : 1
          style.zero? ? attributes.delete(:underline) : attributes[:underline] = style
        when 5, 6 then attributes[:blink] = true
        when 7 then attributes[:inverse] = true
        when 8 then attributes[:hidden] = true
        when 9 then attributes[:strikethrough] = true
        when 21 then attributes[:underline] = 2
        when 22 then attributes.delete(:bold); attributes.delete(:dim)
        when 23 then attributes.delete(:italic)
        when 24 then attributes.delete(:underline)
        when 25 then attributes.delete(:blink)
        when 27 then attributes.delete(:inverse)
        when 28 then attributes.delete(:hidden)
        when 29 then attributes.delete(:strikethrough)
        when 30..37 then grid.foreground = value - 30
        when 40..47 then grid.background = value - 40
        when 90..97 then grid.foreground = value - 90 + 8
        when 100..107 then grid.background = value - 100 + 8
        when 39 then grid.foreground = nil
        when 49 then grid.background = nil
        when 38, 48, 58
          color = color_parameter(parts, groups, index)
          index += color[:consumed]
          if color[:value]
            case value
            when 38 then grid.foreground = color[:value]
            when 48 then grid.background = color[:value]
            else attributes[:underline_color] = color[:value]
            end
          end
        when 59 then attributes.delete(:underline_color)
        end
        index += 1
      end
      grid.attributes = attributes.freeze
    end

    def color_parameter(parts, groups, index)
      consumed = 0
      color = if parts.length > 1
        kind = parts[1].to_i
        kind == 5 ? parts[2]&.to_i : kind == 2 && parts.length >= 5 ? parts.last(3).map(&:to_i) : nil
      else
        kind = groups[index + 1]&.to_i
        count = kind == 5 ? 1 : kind == 2 ? 3 : 0
        if count.positive?
          consumed = count + 1
          index + consumed >= groups.length ? nil : count == 1 ? groups[index + 2].to_i : groups[index + 2, count].map(&:to_i)
        end
      end
      color = color.map { |part| part.clamp(0, 255) }.freeze if color.is_a?(Array)
      color = color.clamp(0, 255) if color.is_a?(Integer)
      {value: color, consumed: consumed}
    end

    def osc(sequence)
      text = sequence.dup.force_encoding(Encoding::UTF_8)
      valid_utf8 = text.valid_encoding?
      command, payload = text.scrub.split(";", 2)
      return reset_colors(command) if command&.match?(/\A1(?:04|1[0-2])\z/) && payload.to_s.empty?
      return unless payload

      case command
      when "0", "2" then @title = payload
      when "7" then update_cwd(payload) if valid_utf8
      when "8"
        _, url = payload.split(";", 2)
        grid.hyperlink = url.nil? || url.empty? ? nil : url.freeze
      when "4" then payload.split(";").each_slice(2).first(256).each { |index, value| indexed_color(index, value) }
      when "10", "11", "12"
        payload.split(";").first(3).each_with_index { |value, index| set_color(DYNAMIC_COLORS[command.to_i + index], command.to_i + index, value) }
      when "104" then payload.split(";").each { |index| reset_colors(command, index) }
      when "52" then copy(payload)
      when "133" then shell_marker(payload)
      end
    end

    def indexed_color(index, value)
      set_color(index.to_i, "4;#{index.to_i}", value) if value && index.match?(/\A\d{1,3}\z/) && index.to_i <= 255
    end

    # The answer holds only digits, so a printed file cannot type words into the shell with it.
    def set_color(name, code, value)
      return unless name

      if value == "?"
        color = @palette[name] unless theme.empty?
        emit("\e]#{code};rgb:#{color.map { |part| format("%02x", part) * 2 }.join("/")}\e\\") if color
      elsif (color = Palette.parse(value))
        @palette.change(name, color)
        grid.mark_all_damage
      end
    end

    # Tells whether the theme is dark (1) or light (2).
    def report_scheme
      return unless (background = theme[:background])

      emit("\e[?997;#{background.zip([299, 587, 114]).sum { |part, weight| part * weight } < 127_500 ? 1 : 2}n")
    end

    def reset_colors(command = nil, index = nil)
      case command
      when nil then @palette.reset
      when "104"
        return if index && !index.match?(/\A\d{1,3}\z/)

        index ? @palette.reset(index.to_i) : (0..255).each { |number| @palette.reset(number) }
      else @palette.reset(DYNAMIC_COLORS[command.to_i - 100])
      end
      grid.mark_all_damage
    end

    # A request to read the clipboard ("?") is not Base64, so it ends here without a reply.
    def copy(payload)
      return unless on_clipboard && (match = /\A[cpqs0-7]*;([A-Za-z0-9+\/]+={0,2})\z/.match(payload))

      text = match[1].unpack1("m").force_encoding(Encoding::UTF_8)
      on_clipboard.call(text.freeze) if text.valid_encoding? && !text.empty?
    end

    def update_cwd(payload)
      match = /\Afile:\/\/([A-Za-z0-9._~%\-:\[\]]*)(\/.*)\z/.match(payload)
      return unless match

      path = URI.decode_uri_component(match[2])
      return unless path.valid_encoding? && !path.match?(/[\x00-\x1f\x7f]/)

      if Gem.win_platform?
        drive_path = /\A\/[A-Za-z]:\//.match?(path)
        path = path.delete_prefix("/") if drive_path
        path = "//#{match[1]}#{path}" if !drive_path && !match[1].empty?
      end
      @cwd = path.freeze
    rescue ArgumentError
      nil
    end

    def shell_marker(payload)
      # Semantic prompt markers may carry options, as in "A;click_events=1".
      case payload.sub(/\A([ABC]);.*\z/m, '\1')
      when "A"
        @pending_command = {id: @next_command_id, prompt_row: grid.history_row}
        @next_command_id += 1
      when "B"
        if @pending_command && !@pending_command[:started_at]
          @pending_command[:input_start] ||= grid.wrap_pending? ? [0, grid.history_row + 1] :
            [grid.cursor_x, grid.history_row]
        end
      when "C"
        start_command if @pending_command && !@pending_command[:started_at]
      else
        finish_command(payload.delete_prefix("D;")) if @pending_command && payload.start_with?("D;")
      end
    end

    def start_command
      @pending_command[:input] = command_input(@pending_command[:input_start])
      @pending_command[:output_start] = grid.history_row
      @pending_command[:started_at] = Time.now.freeze
      @pending_command[:keyboard] = @keyboard.map(&:dup)
      @pending_command[:cwd] = cwd&.dup&.freeze
    end

    def finish_command(value)
      return unless @pending_command[:started_at]
      return unless /\A\d{1,10}\z/.match?(value)

      status = value.to_i
      return if status > 0xffffffff

      pending = @pending_command
      # A program that crashed cannot restore the keys it changed, and the shell would not understand them.
      @keyboard = pending[:keyboard]
      finished_at = Time.now.freeze
      output_range = pending[:output_start] && (pending[:output_start]..grid.history_row).freeze
      command = Command.new(id: pending[:id], prompt_row: pending[:prompt_row], input: (pending[:input] || "").freeze,
        output_range: output_range, exit_status: status, started_at: pending[:started_at], finished_at: finished_at,
        cwd: pending[:cwd] || cwd)
      @pending_command = nil
      @commands.shift if @commands.length == @command_limit && @command_limit.positive?
      @commands << command if @command_limit.positive?
      @on_command&.call(command)
    end

    def command_input(start)
      return "" unless start
      return "" if start[1] > grid.history_row

      base = grid.scrollback.total - grid.scrollback.length
      first = [start[1] - base, 0].max
      last = grid.history_row - base
      return "" if last.negative?

      finish = grid.wrap_pending? ? grid.columns : grid.cursor_x
      first_column = start[1] < base ? 0 : start[0]
      input = grid.selection([first_column, first], [finish, last], history: true).sub(/\n+\z/, "")
      if input.bytesize > 65_536
        # ponytail: terminal cells are the source of truth; add explicit command metadata if 64 KiB commands matter.
        input = input.byteslice(0, 65_536)
        input = input.byteslice(0, input.bytesize - 1) until input.valid_encoding?
      end
      input
    end

    def dcs(sequence)
      return unless sequence.start_with?("$q")

      request = sequence.delete_prefix("$q")
      answer = case request
      when "m" then sgr_report
      when "r" then "#{grid.scroll_top + 1};#{grid.scroll_bottom + 1}r"
      when "s" then "#{grid.scroll_left + 1};#{grid.scroll_right + 1}s" if modes[69]
      when " q" then cursor_style_report
      end
      emit("\eP#{answer ? 1 : 0}$r#{answer}\e\\")
    end

    def emit(bytes)
      @reply ? @reply.call(bytes) : @replies << bytes
    end
  end
end
