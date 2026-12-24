# frozen_string_literal: true

module Tarazed
  # Lays out rows at another width, joining the rows that one line had wrapped over.
  class Reflow
    attr_reader :rows

    def initialize(source, columns, cursor: nil)
      @columns, @rows = columns, []
      @starts, @offsets = [], []
      index = 0
      while index < source.length
        last = index
        last += 1 while last + 1 < source.length && Reflow.wrapped(source[last])
        add_line(source, index, last, cursor)
        index = last + 1
      end
    end

    def self.wrapped(row) = row.instance_variable_get(:@wrapped)

    def self.used(row)
      last = row.rindex { |cell| cell.text != " " || !cell.attributes.empty? || cell.hyperlink }
      last ? last + 1 : 0
    end

    # The new row and column of a cell. A column equal to the width means that the next character wraps.
    def position(index, column)
      row, offset = @starts.fetch(index)
      offset += column
      row += 1 while row + 1 < @rows.length && @offsets[row + 1].positive? && offset >= @offsets[row + 1]
      [row, offset - @offsets[row]]
    end

    private

    def add_line(source, first, last, cursor)
      cells = source[first]
      length = 0
      if first < last
        cells = []
        (first...last).each do |index|
          @starts << [@rows.length, cells.length]
          cells.concat(source[index].first(Reflow.wrapped(source[index])))
        end
        length = cells.length
        cells.concat(source[last])
      end
      @starts << [@rows.length, length]
      length += Reflow.used(source[last]) if cells.length > @columns
      length = [length, @starts[cursor[0]][1] + cursor[1]].max if cursor && cursor[0].between?(first, last)

      return add_row(cells.length > @columns ? cells.first(@columns) : cells, 0) if length <= @columns

      offset = 0
      while offset < length
        count = @columns
        count -= 1 if count > 1 && offset + count < length && cells[offset + count].width.zero?
        row = cells[offset, [count, length - offset].min]
        add_row(row, offset)
        offset += count
        row.instance_variable_set(:@wrapped, count) if offset < length
      end
    end

    def add_row(row, offset)
      @rows << row
      @offsets << offset
    end
  end
end
