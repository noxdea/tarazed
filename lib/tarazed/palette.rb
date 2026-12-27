# frozen_string_literal: true

module Tarazed
  # The colors a program can ask for and change: 0 to 255, :foreground, :background, and :cursor.
  class Palette
    BASIC = [[0, 0, 0], [205, 0, 0], [0, 205, 0], [205, 205, 0], [0, 0, 238], [205, 0, 205], [0, 205, 205], [229, 229, 229],
      [127, 127, 127], [255, 0, 0], [0, 255, 0], [255, 255, 0], [92, 92, 255], [255, 0, 255], [0, 255, 255], [255, 255, 255]]
    CUBE = [0, 95, 135, 175, 215, 255].then { |levels| levels.product(levels, levels) }
    GRAYS = (8..238).step(10).map { |level| [level] * 3 }
    DEFAULTS = (BASIC + CUBE + GRAYS).each(&:freeze).freeze
    NAMES = [*0..255, :foreground, :background, :cursor].freeze
    private_constant :BASIC, :CUBE, :GRAYS, :DEFAULTS, :NAMES

    attr_reader :theme

    def initialize
      @theme = {}.freeze
      @changes = {}
    end

    def theme=(colors)
      valid = colors.all? do |name, color|
        NAMES.include?(name) && color.is_a?(Array) && color.length == 3 &&
          color.all? { |part| part.is_a?(Integer) && part.between?(0, 255) }
      end
      raise ArgumentError, "a theme maps 0 to 255, :foreground, :background, and :cursor to [red, green, blue]" unless valid

      @theme = colors.transform_values { |color| color.dup.freeze }.freeze
    end

    def [](name) = @changes[name] || theme[name] || (DEFAULTS[name] if name.is_a?(Integer) && name.between?(0, 255))

    def change(name, color)
      @changes[name] = color.freeze if NAMES.include?(name)
    end

    def reset(name = nil) = name ? @changes.delete(name) : @changes.clear

    # Reads the two common notations of X11: "rgb:ff/ff/ff" and "#ffffff", each with one to four digits a part.
    def self.parse(text)
      if (match = %r{\Argb:(\h{1,4})/(\h{1,4})/(\h{1,4})\z}.match(text))
        match.captures.map { |part| (part.hex * 255.0 / (16**part.length - 1)).round }
      elsif /\A#(?:\h{3}){1,4}\z/.match?(text)
        # Unlike the other notation, short numbers are the leading digits.
        text.delete_prefix("#").scan(/\h{#{text.length / 3}}/).map { |part| part.ljust(2, "0")[0, 2].hex }
      end
    end
  end
end
