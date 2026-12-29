# frozen_string_literal: true

require "set"
require "unicode/display_width"

module Tarazed
  class Grid
    # Longer than any emoji sequence. Without a bound, a run of combining marks costs quadratic time.
    MAX_CELL_BYTES = 256
    HOME = [0, 0, nil, nil, {}.freeze, nil, false, false].freeze
    DEFAULT_CELL = Cell.new(text: " ", width: 1, attributes: HOME[4]).freeze
    CACHE_LIMIT = 4_096
    PEN_LIMIT = 256
    STYLE_LIMIT = 64
    # A pen keeps cells by byte, and those of other characters in a table behind them.
    WIDE_GLYPHS = 256
    # ponytail: older rows keep their width, and a renderer cuts them; lay them out when shown if that matters.
    REFLOW_ROWS = 10_000
    private_constant :MAX_CELL_BYTES, :HOME, :DEFAULT_CELL, :CACHE_LIMIT, :PEN_LIMIT, :STYLE_LIMIT, :WIDE_GLYPHS, :REFLOW_ROWS

    attr_reader :columns, :rows, :cells, :scrollback, :cursor_x, :cursor_y, :scroll_top, :scroll_bottom,
      :scroll_left, :scroll_right,
      :synchronized, :foreground, :background, :attributes, :hyperlink
    attr_accessor :autowrap, :insert_mode, :origin_mode, :cursor_visible, :cursor_shape, :cursor_blink

    def initialize(columns: 80, rows: 24, scrollback: 10_000)
      validate_dimensions(columns, rows)
      @columns, @rows = columns, rows
      @scrollback = Scrollback.new(scrollback)
      @pens, @widths, @clusters = {}, {}, {}
      @styles = {}.compare_by_identity
      reset
    end

    def foreground=(value)
      @foreground = value
      @pen = @blank = nil
    end

    def background=(value)
      @background = value
      @pen = @blank = nil
    end

    def attributes=(value)
      @attributes = value.frozen? ? value : value.dup.freeze
      @pen = nil
    end

    def hyperlink=(value)
      @hyperlink = value
      @pen = nil
    end

    def reset
      self.foreground = self.background = self.hyperlink = nil
      self.attributes = HOME[4]
      @autowrap = @cursor_visible = true
      @insert_mode = @origin_mode = false
      @cursor_shape = @cursor_blink = nil
      @cursor_x = @cursor_y = 0
      @wrap_pending = false
      @alternate = @alternate_saved = nil
      reset_margins
      @cells = Array.new(rows) { blank_row }
      @damage_rows = Set.new
      @synchronized = false
      mark_all_damage
      @tabs = (8...columns).step(8).to_a
      save_cursor
    end

    # DECSTR restores the defaults without erasing the screen or moving the cursor.
    def soft_reset
      self.foreground = self.background = self.hyperlink = nil
      self.attributes = HOME[4]
      @autowrap = @cursor_visible = true
      @insert_mode = @origin_mode = false
      @cursor_shape = @cursor_blink = nil
      reset_margins
      @saved = HOME
      mark_damage(cursor_y)
    end

    # Return the inclusive range of rows changed since the last clear.
    # A renderer can rebuild only this range and then call #clear_damage.
    def damage
      return if @damage_rows.empty?

      @damage_rows.min..@damage_rows.max
    end

    def damage_rows = @damage_rows.to_a.sort.freeze
    def clear_damage = (@damage_rows.clear; self)
    def mark_damage(row) = (@damage_rows.add(row) if row.between?(0, rows - 1); self)
    def mark_all_damage = (@damage_rows.merge(0...rows) if @damage_rows.length < rows; self)
    def synchronized? = @synchronized
    def synchronized=(value)
      @synchronized = !!value
    end

    def [](row, column = nil) = column ? cells[row]&.[](column) : cells[row]
    def alternate? = !@alternate.nil?
    def lines = cells.map { |row| row.map(&:text).join.rstrip }
    def text = lines.join("\n")
    def history_row = scrollback.total + cursor_y
    def wrap_pending? = @wrap_pending

    def put(char)
      mark_damage(cursor_y)
      width = cached_width(char)
      previous_x = @wrap_pending ? cursor_x : cursor_x - 1
      if previous_x >= 0 && !char.ascii_only? && cells[cursor_y][previous_x].text.bytesize < MAX_CELL_BYTES
        previous_x -= 1 if cells[cursor_y][previous_x].width.zero? && previous_x.positive?
        previous = cells[cursor_y][previous_x]
        joined = previous.text + char
        if (width_of_cluster = cluster_width(joined))
          limit = line_end
          width = [width_of_cluster, columns].min
          if previous_x + width > limit && autowrap && limit - scroll_left >= width
            cells[cursor_y][previous_x] = blank
            wrap_line(previous_x)
            return put(joined)
          end
          width = [width, limit - previous_x].min
          clear_wide(cursor_y, previous_x + 1) if width == 2 && previous.width < 2
          cells[cursor_y][previous_x + 1] = blank if width < previous.width
          cells[cursor_y][previous_x] = previous.dup.tap { |cell| cell.text, cell.width = joined.freeze, width }.freeze
          if width == 2
            cells[cursor_y][previous_x + 1] = previous.dup.tap { |cell| cell.text, cell.width = "", 0 }.freeze
          end
          @cursor_x = [previous_x + width, limit - 1].min
          @wrap_pending = previous_x + width >= limit
          return
        end
      end
      return if width.zero?

      limit = line_end
      width = 1 if width > limit - scroll_left && width > limit - cursor_x
      if @wrap_pending || (width == 2 && cursor_x == limit - 1)
        if autowrap
          wrap_line(@wrap_pending ? columns : columns - 1)
          limit = line_end
        elsif width == 2
          return
        end
        @wrap_pending = false
      end
      insert_characters(width) if insert_mode
      clear_wide(cursor_y, cursor_x)
      clear_wide(cursor_y, cursor_x + 1) if width == 2
      cells[cursor_y][cursor_x] = styled_cell(-char, width)
      cells[cursor_y][cursor_x + 1] = pen[0] ||= styled_cell("", 0) if width == 2
      if cursor_x + width >= limit
        @cursor_x = limit - 1
        @wrap_pending = true
      else
        @cursor_x += width
      end
    end

    # Internal parser fast path for printable ASCII; callers normally use VT#feed.
    def put_ascii(text)
      return text.each_char { |char| put(char) } if insert_mode
      return replace_screen(text) if text.bytesize >= columns * rows && scrollback.limit.zero? && pristine_default_screen?

      put_ascii_rows(text)
    end

    # Internal parser fast path for SGR: the same parameters lead from one style to the same other one.
    def change_style(parameters)
      styles = @styles[pen] ||= {}
      if (style = styles[parameters])
        @foreground, @background, @attributes, @pen = style
        @blank = nil
      else
        yield
        styles.clear if styles.length >= STYLE_LIMIT
        styles[parameters] = [foreground, background, attributes, pen].freeze
      end
    end

    # Internal parser fast path for characters of one width that never join each other.
    def put_run(chars, width)
      return chars.each { |char| put(char) } if insert_mode || side_margins? || columns < width

      # The text before the run can still take the first one into its cell.
      put(chars.first)
      glyphs = pen[WIDE_GLYPHS] ||= {}
      glyphs.clear if glyphs.length >= CACHE_LIMIT
      tail = pen[0] ||= styled_cell("", 0) if width == 2
      offset = 1
      while offset < chars.length
        mark_damage(cursor_y)
        if @wrap_pending || cursor_x + width > columns
          if autowrap
            wrap_line(@wrap_pending ? columns : columns - 1)
          elsif width == 2
            return
          end
          @wrap_pending = false
        end
        run = chars[offset, (columns - cursor_x) / width].map { |char| glyphs[char] ||= styled_cell(-char, width) }
        offset += run.length
        run = run.flat_map { |cell| [cell, tail] } if width == 2
        clear_wide(cursor_y, cursor_x)
        clear_wide(cursor_y, cursor_x + run.length - 1)
        cells[cursor_y][cursor_x, run.length] = run
        @wrap_pending = cursor_x + run.length >= columns
        @cursor_x = [cursor_x + run.length, columns - 1].min
      end
    end

    def self.width(char)
      return 1 if char.bytesize == 1 && char.ord.between?(32, 126)

      Unicode::DisplayWidth.of(char, ambiguous: 1, emoji: :rgi)
    end

    def move(x: cursor_x, y: cursor_y, relative: false)
      previous_y = cursor_y
      if relative
        x += cursor_x
        y += cursor_y
      end
      top, bottom = origin_mode ? [scroll_top, scroll_bottom] : [0, rows - 1]
      @cursor_x = origin_mode ? x.clamp(scroll_left, scroll_right) : x.clamp(0, columns - 1)
      @cursor_y = y.clamp(top, bottom)
      @wrap_pending = false
      mark_damage(previous_y).mark_damage(@cursor_y)
    end

    # Relative vertical moves stop at a scroll margin unless the cursor is already past it.
    def move_vertical(count, x: cursor_x)
      top = cursor_y < scroll_top ? 0 : scroll_top
      bottom = cursor_y > scroll_bottom ? rows - 1 : scroll_bottom
      move(x: x, y: (cursor_y + count).clamp(top, bottom))
    end

    def move_horizontal(count)
      left = cursor_x < scroll_left ? 0 : scroll_left
      move(x: (cursor_x + count).clamp(left, line_end - 1))
    end

    def position(row, column)
      move(x: column - 1 + (origin_mode ? scroll_left : 0), y: row - 1 + (origin_mode ? scroll_top : 0))
    end

    def carriage_return = move(x: cursor_x < scroll_left ? 0 : scroll_left)
    def backspace = move_horizontal(-1)

    def linefeed
      @wrap_pending = false
      if cursor_y == scroll_bottom
        scroll_up if between_sides?
      elsif cursor_y < rows - 1
        mark_damage(cursor_y)
        @cursor_y += 1
        mark_damage(cursor_y)
      end
    end

    def reverse_index
      @wrap_pending = false
      return (scroll_down if between_sides?) if cursor_y == scroll_top

      mark_damage(cursor_y)
      @cursor_y = [0, cursor_y - 1].max
      mark_damage(cursor_y)
    end

    def tab(count = 1, backward: false)
      return if @wrap_pending

      count.times do
        stop = if backward
          @tabs.reverse.find { |column| column < cursor_x }
        else
          @tabs.find { |column| column > cursor_x }
        end
        move(x: backward ? stop || 0 : [stop || columns, line_end - 1].min)
      end
    end

    def tab_set = @tabs = (@tabs + [cursor_x]).uniq.sort
    def tab_clear(all: false) = all ? @tabs.clear : @tabs.delete(cursor_x)

    def margins(top = 1, bottom = rows)
      bottom = [bottom, rows].min
      return unless top >= 1 && top < bottom

      @scroll_top, @scroll_bottom = top - 1, bottom - 1
      position(1, 1)
    end

    # Scrolling and the insertion and deletion of text then leave the columns outside alone.
    def side_margins(left = 1, right = columns)
      right = [right, columns].min
      return unless left >= 1 && left < right

      @scroll_left, @scroll_right = left - 1, right - 1
      position(1, 1)
    end

    def reset_side_margins = (@scroll_left, @scroll_right = 0, columns - 1)

    def scroll_up(count = 1)
      return shift_rows(scroll_top, count) if side_margins?

      [count, scroll_bottom - scroll_top + 1].min.times do
        removed = cells.delete_at(scroll_top)
        # Cells are frozen and the row has left the screen for good, so the scrollback needs no copy.
        scrollback.push(removed.freeze) if scroll_top.zero? && !alternate?
        cells.insert(scroll_bottom, blank_row)
      end
      mark_all_damage
    end

    def scroll_down(count = 1)
      return shift_rows(scroll_top, -count) if side_margins?

      [count, scroll_bottom - scroll_top + 1].min.times do
        cells.delete_at(scroll_bottom)
        cells.insert(scroll_top, blank_row)
      end
      mark_all_damage
    end

    def erase_display(mode = 0)
      case mode
      when 0
        erase_line(0)
        ((cursor_y + 1)...rows).each { |row| cells[row] = blank_row }
      when 1
        (0...cursor_y).each { |row| cells[row] = blank_row }
        erase_line(1)
      when 2 then @cells = Array.new(rows) { blank_row }
      when 3 then scrollback.clear
      end
      mark_all_damage
    end

    def erase_line(mode = 0)
      first, last = case mode
      when 0 then [@wrap_pending ? cursor_x + 1 : cursor_x, columns - 1]
      when 1 then [0, cursor_x]
      when 2 then [0, columns - 1]
      else return
      end
      erase_cells(first, last)
      mark_wrapped(cells[cursor_y], nil) unless mode == 1
    end

    def erase_characters(count = 1)
      last = [cursor_x + count, columns].min - 1
      erase_cells(cursor_x, last)
      mark_wrapped(cells[cursor_y], nil) if last == columns - 1
      @wrap_pending = false
    end

    def insert_characters(count = 1)
      return shift_columns(cursor_x, -count, cursor_y..cursor_y) if side_margins?

      clear_wide(cursor_y, cursor_x) if cells[cursor_y][cursor_x].width.zero?
      cells[cursor_y].insert(cursor_x, *Array.new([count, columns - cursor_x].min, blank))
      cells[cursor_y] = cells[cursor_y].first(columns)
      normalize_row(cells[cursor_y])
      mark_damage(cursor_y)
      @wrap_pending = false
    end

    def delete_characters(count = 1)
      return shift_columns(cursor_x, count, cursor_y..cursor_y) if side_margins?

      clear_wide(cursor_y, cursor_x)
      count = [count, columns - cursor_x].min
      cells[cursor_y].slice!(cursor_x, count)
      cells[cursor_y].concat(Array.new(count, blank))
      normalize_row(cells[cursor_y])
      mark_wrapped(cells[cursor_y], nil)
      mark_damage(cursor_y)
      @wrap_pending = false
    end

    # Move the columns from the cursor to the right margin, in every row between the margins.
    def insert_columns(count = 1) = (shift_columns(cursor_x, -count) if cursor_y.between?(scroll_top, scroll_bottom))
    def delete_columns(count = 1) = (shift_columns(cursor_x, count) if cursor_y.between?(scroll_top, scroll_bottom))

    # DECBI and DECFI move the cursor, or the text when the cursor is at the margin.
    def back_index
      return insert_columns if cursor_x == scroll_left

      move(x: cursor_x - 1)
    end

    def forward_index
      return move(x: cursor_x + 1) unless cursor_x == scroll_right

      shift_columns(scroll_left, 1) if cursor_y.between?(scroll_top, scroll_bottom)
    end

    # ECMA-48 moves the cursor to the line home position after inserting or deleting lines.
    def insert_lines(count = 1)
      return unless cursor_y.between?(scroll_top, scroll_bottom) && between_sides?
      return shift_rows(cursor_y, -count).carriage_return if side_margins?

      [count, scroll_bottom - cursor_y + 1].min.times do
        cells.delete_at(scroll_bottom)
        cells.insert(cursor_y, blank_row)
      end
      carriage_return
      mark_all_damage
    end

    def delete_lines(count = 1)
      return unless cursor_y.between?(scroll_top, scroll_bottom) && between_sides?
      return shift_rows(cursor_y, count).carriage_return if side_margins?

      [count, scroll_bottom - cursor_y + 1].min.times do
        cells.delete_at(cursor_y)
        cells.insert(scroll_bottom, blank_row)
      end
      carriage_return
      mark_all_damage
    end

    def alignment_test
      reset_margins
      filled = Cell.new(text: "E", width: 1, foreground: foreground, background: background, attributes: HOME[4]).freeze
      @cells = Array.new(rows) { Array.new(columns, filled) }
      @cursor_x = @cursor_y = 0
      @wrap_pending = false
      mark_all_damage
    end

    def save_cursor
      @saved = [cursor_x, cursor_y, foreground, background, attributes, hyperlink, origin_mode, @wrap_pending]
    end

    def restore_cursor
      return unless @saved

      mark_damage(cursor_y)
      @cursor_x, @cursor_y, self.foreground, self.background, self.attributes, self.hyperlink, @origin_mode,
        @wrap_pending = @saved
      @cursor_x = cursor_x.clamp(0, columns - 1)
      @cursor_y = cursor_y.clamp(0, rows - 1)
      mark_damage(cursor_y)
    end

    # Each screen keeps its own saved cursor, so a full-screen program cannot disturb the shell's.
    def alternate(enable, save: true)
      if enable && !alternate?
        save_cursor if save
        @alternate, @primary_saved, @saved = cells, @saved, @alternate_saved || HOME
        @cells = Array.new(rows) { blank_row }
        @cursor_x = @cursor_y = 0
        reset_margins
        @wrap_pending = false
        mark_all_damage
      elsif !enable && alternate?
        @cells, @alternate_saved, @saved, @alternate = @alternate, @saved, @primary_saved, nil
        reset_margins
        restore_cursor if save
        mark_all_damage
      end
    end

    # Another width lays the lines of the primary screen and the scrollback out again, but cuts the rows from
    # fixed_row on: a shell draws its prompt again itself. Rows count from the start of the history, as in
    # history_row. Returns a function from such a row number to the new one.
    def resize(columns:, rows:, fixed_row: nil)
      validate_dimensions(columns, rows)
      previous_columns, previous_rows = @columns, @rows
      @cursor_x += 1 if @wrap_pending && columns != previous_columns
      @columns, @rows = columns, rows
      moved = :itself.to_proc
      wraps = @wrap_pending && columns == previous_columns
      if alternate?
        @cursor_y -= resize_screen(cells, cursor_y).length
        x, y, *style, pending = @primary_saved
        if columns == previous_columns
          y -= hide_rows(@alternate, y)
        else
          x += 1 if pending
          @alternate, x, y, moved = reflow(@alternate, x, y, previous_rows, nil)
          pending = x == columns
          x -= 1 if pending
        end
        @primary_saved = [x, y, *style, pending].freeze
      elsif columns == previous_columns
        @cursor_y -= hide_rows(cells, cursor_y)
      else
        @cells, @cursor_x, @cursor_y, moved = reflow(cells, cursor_x, cursor_y, previous_rows, fixed_row)
        wraps = cursor_x == columns
      end
      added_tabs = (previous_columns...columns).select { |column| column.positive? && (column % 8).zero? }
      @tabs = (@tabs.select { |column| column < columns } + added_tabs).uniq.sort
      reset_margins
      move
      @wrap_pending = wraps
      @damage_rows.clear
      mark_all_damage
      moved
    end

    # Coordinates are [column, row]; finish is exclusive, including scrollback
    # when history: true. This is suitable for selection/copy without a renderer.
    def selection(start, finish, history: false)
      source = history ? scrollback.to_a + cells : cells
      start, finish = finish, start if ([start[1], start[0]] <=> [finish[1], finish[0]]) == 1
      parts = (start[1]..finish[1]).map do |row|
        next ["", false] unless source[row]

        first = row == start[1] ? start[0] : 0
        last = row == finish[1] ? finish[0] : columns
        wrapped = source[row].instance_variable_get(:@wrapped) if row < finish[1]
        part = source[row][first...(wrapped ? [last, wrapped].min : last)].to_a.map(&:text).join
        [wrapped ? part : part.rstrip, wrapped]
      end
      parts.each_with_index.each_with_object(+"") do |((part, _), index), text|
        text << "\n" if index.positive? && !parts[index - 1][1]
        text << part
      end
    end

    def links(row)
      line = cells.fetch(row).map(&:text).join
      explicit = []
      cells[row].each_with_index do |cell, column|
        next unless cell.hyperlink

        if explicit.last && explicit.last[:url] == cell.hyperlink && explicit.last[:end_column] == column
          explicit.last[:end_column] = column + 1
        else
          explicit << {url: cell.hyperlink, column: column, end_column: column + 1}
        end
      end
      columns_by_character = cells[row].each_with_index.flat_map { |cell, column| [column] * cell.text.length }
      line.to_enum(:scan, %r{https?://[^\s<>"']+}).each do
        found = Regexp.last_match
        last = columns_by_character[found.end(0) - 1]
        explicit << {url: found[0], column: columns_by_character[found.begin(0)], end_column: last + cells[row][last].width}
      end
      explicit.uniq
    end

    def search(query, regex: false, history: true, normalize: true)
      source = history ? scrollback.to_a + cells : cells
      scrollback.search(query, regex: regex, normalize: normalize, rows: source)
    end

    def file_paths(row, cwd: Dir.pwd)
      line = cells.fetch(row).map(&:text).join
      line.scan(%r{(?:\A|[\s("'])([^\s:"'()]+):(\d+)(?::(\d+))?}).filter_map do |name, number, column|
        absolute = File.expand_path(name, cwd)
        {path: absolute, line: number.to_i, column: column ? column.to_i : 1} if File.file?(absolute)
      end
    end

    private

    def reset_margins
      @scroll_top, @scroll_bottom = 0, rows - 1
      reset_side_margins
    end

    def side_margins? = scroll_right - scroll_left + 1 < columns
    def between_sides? = cursor_x.between?(scroll_left, scroll_right)
    # The column behind the last one that text from the cursor on can reach.
    def line_end = cursor_x > scroll_right ? columns : scroll_right + 1

    # Text between side margins is a part of the row, so it does not make the row continue on the next one.
    def wrap_line(length)
      mark_wrapped(cells[cursor_y], length) unless side_margins?
      @cursor_x = cursor_x < scroll_left ? 0 : scroll_left
      linefeed
    end

    # Moves the text between the side margins up by count rows, or down when it is negative.
    def shift_rows(top, count)
      parts = (top..scroll_bottom).map do |row|
        cut_wide(row, scroll_left)
        cut_wide(row, scroll_right + 1)
        cells[row][scroll_left..scroll_right]
      end
      parts = shifted(parts, count) { Array.new(scroll_right - scroll_left + 1, blank) }
      parts.each_with_index do |part, index|
        cells[top + index][scroll_left, part.length] = part
        normalize_row(cells[top + index])
        mark_wrapped(cells[top + index], nil)
      end
      mark_all_damage
    end

    # Moves the text between the column and the right margin left, or right when count is negative.
    def shift_columns(first, count, lines = scroll_top..scroll_bottom)
      return unless between_sides?

      lines.each do |line|
        row = cells[line]
        cut_wide(line, first)
        cut_wide(line, scroll_right + 1)
        part = shifted(row[first..scroll_right], count) { blank }
        row[first, part.length] = part
        normalize_row(row)
        mark_wrapped(row, nil)
        mark_damage(line)
      end
      @wrap_pending = false
    end

    def shifted(items, count)
      added = Array.new([count.abs, items.length].min) { yield }
      count.positive? ? items.drop(added.length) + added : added + items.first(items.length - added.length)
    end

    def validate_dimensions(columns, rows)
      return if columns.is_a?(Integer) && rows.is_a?(Integer) && columns.positive? && rows.positive?

      raise ArgumentError, "terminal dimensions must be positive integers"
    end

    def pristine_default_screen?
      cursor_x.zero? && cursor_y.zero? && !@wrap_pending && !alternate? && autowrap && scroll_bottom - scroll_top + 1 == rows &&
        !side_margins? && foreground.nil? && background.nil? && hyperlink.nil? && attributes.empty? &&
        cells.all? { |row| row.all? { |cell| cell == DEFAULT_CELL } }
    end

    # Without a scrollback, only the rows that stay on screen need cells.
    def replace_screen(text)
      complete_rows, remainder = text.bytesize.divmod(columns)
      skipped = complete_rows - (remainder.zero? ? rows : rows - 1)
      scrollback.advance(skipped)
      put_ascii_rows(text.byteslice((skipped * columns)..))
    end

    def put_ascii_rows(text)
      glyphs = pen
      offset = 0
      while offset < text.bytesize
        mark_damage(cursor_y)
        if @wrap_pending
          @wrap_pending = false
          wrap_line(columns) if autowrap
        end
        limit = line_end
        count = [limit - cursor_x, text.bytesize - offset, 1_024].min
        clear_wide(cursor_y, cursor_x)
        clear_wide(cursor_y, cursor_x + count - 1)
        bytes = text.byteslice(offset, count).bytes
        run = glyphs.values_at(*bytes)
        run = bytes.map { |byte| glyphs[byte] ||= styled_cell(byte.chr(Encoding::UTF_8).freeze, 1) } if run.include?(nil)
        cells[cursor_y][cursor_x, count] = run
        offset += count
        if cursor_x + count >= limit
          @cursor_x = limit - 1
          @wrap_pending = true
        else
          @cursor_x += count
        end
      end
    end

    # Cells are frozen, so equal ones are shared between positions and with the scrollback.
    def pen
      @pen ||= begin
        [@pens, @styles].each(&:clear) if @pens.length >= PEN_LIMIT
        @pens[[foreground, background, attributes, hyperlink]] ||= []
      end
    end

    def styled_cell(text, width)
      Cell.new(text: text, width: width, foreground: foreground, background: background, attributes: attributes,
        hyperlink: hyperlink).freeze
    end

    # A character takes one or two cells here, even the few that Unicode draws wider.
    def cached_width(char)
      return 1 if char.bytesize == 1 && char.ord.between?(32, 126)

      @widths.clear if @widths.length >= CACHE_LIMIT
      @widths[char] ||= [self.class.width(char), 2].min
    end

    # The width of one grapheme cluster, or false when the text is more than one.
    def cluster_width(text)
      @clusters.clear if @clusters.length >= CACHE_LIMIT
      @clusters.fetch(text) { @clusters[text] = text.match?(/\A\X\z/) && [self.class.width(text), 2].min }
    end

    def blank
      @blank ||= Cell.new(text: " ", width: 1, foreground: foreground, background: background, attributes: HOME[4]).freeze
    end

    def blank_row = Array.new(columns, blank)
    # The count of columns whose text continues on the next row, or nil when the line ends here.
    def mark_wrapped(row, length) = row.instance_variable_set(:@wrapped, length)

    def erase_cells(first, last)
      if first <= last
        clear_wide(cursor_y, first)
        clear_wide(cursor_y, last)
        cells[cursor_y].fill(blank, first, last - first + 1)
      end
      mark_damage(cursor_y)
    end

    def hide_rows(screen, cursor)
      resize_screen(screen, cursor).each { |row| scrollback.push(row) }.length
    end

    def reflow(screen, cursor_x, cursor_y, previous_rows, fixed_row)
      history = scrollback.to_a
      skipped = [history.length - REFLOW_ROWS, 0].max
      skipped -= 1 while skipped.positive? && Reflow.wrapped(history[skipped - 1])
      base = scrollback.total - history.length + skipped
      top = history.length - skipped
      used = [cursor_y, screen.rindex { |row| Reflow.used(row).positive? } || 0].max + 1
      source = history.drop(skipped).concat(screen.first(used))
      fixed = fixed_row ? (fixed_row - base).clamp(0, source.length) : source.length

      layout = Reflow.new(source.first(fixed), columns, cursor: [top + cursor_y, cursor_x])
      locate = lambda do |index, column|
        index < fixed ? layout.position(index, column) : [index - fixed + layout.rows.length, [column, columns - 1].min]
      end
      all = layout.rows + source.drop(fixed)
      cursor_row, cursor_x = locate.call(top + cursor_y, cursor_x)
      top = locate.call(top, 0).first
      # A full screen stays full; one that was cleared does not get its old lines back.
      top = [top, all.length - [previous_rows, rows].min].min if used == previous_rows
      top = [top, cursor_row + 1 - rows, 0].max

      scrollback.replace(history.first(skipped).concat(all.first(top)), base + top)
      screen = all[top, rows].map { |row| row.frozen? ? row.dup : row }
      resize_screen(screen, cursor_row - top)
      moved = ->(row) { row < base ? row : base + locate.call(row - base, 0).first }
      [screen, cursor_x, cursor_row - top, moved]
    end

    # Drop rows below the cursor before rows above it, and return the ones that left the top.
    def resize_screen(screen, cursor)
      removed = screen.shift([cursor + 1 - rows, 0].max)
      screen.pop([screen.length - rows, 0].max)
      screen << [] while screen.length < rows
      screen.each do |row|
        row.slice!(columns, row.length) if row.length > columns
        row.concat(Array.new(columns - row.length, DEFAULT_CELL))
        normalize_row(row)
      end
      removed
    end

    def clear_wide(row, column)
      return unless column.between?(0, columns - 1)

      cell = cells[row][column]
      cells[row][column - 1] = blank if cell.width.zero? && column.positive?
      cells[row][column + 1] = blank if cell.width == 2 && column + 1 < columns
    end

    # Removes the wide character that an edge in front of the column cuts.
    def cut_wide(row, column)
      cells[row][column - 1, 2] = [blank, blank] if cells[row][column]&.width&.zero?
    end

    def normalize_row(row)
      row.each_with_index do |cell, column|
        invalid_lead = cell.width == 2 && (column == columns - 1 || row[column + 1].width != 0)
        invalid_tail = cell.width.zero? && (column.zero? || row[column - 1].width != 2)
        row[column] = blank if invalid_lead || invalid_tail
      end
    end
  end
end
