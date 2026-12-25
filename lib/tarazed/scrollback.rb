# frozen_string_literal: true

module Tarazed
  class Scrollback
    include Enumerable

    attr_reader :limit, :total

    def initialize(limit)
      raise ArgumentError, "scrollback limit must be nonnegative" unless limit.is_a?(Integer) && limit >= 0

      @limit = limit
      @total = 0
      clear
    end

    def clear = @rows = []
    def length = @rows.length
    alias size length
    def [](index) = @rows[index]
    def each(&block) = block ? @rows.each(&block) : enum_for(__method__)

    def push(cells)
      advance(1)
      return if limit.zero?

      @rows.shift if @rows.length == limit
      @rows << (cells.frozen? ? cells : freeze_row(cells))
    end

    # total counts the rows that ever left the screen, so the last of the given rows is number total - 1.
    def replace(rows, total)
      @rows = rows.last(limit).map { |cells| cells.frozen? ? cells : freeze_row(cells) }
      @total = total
    end

    def search(query, regex: false, normalize: true, rows: @rows)
      matcher = regex ? Regexp.new(query.to_s) : query.to_s
      matcher = matcher.unicode_normalize(:nfc) if normalize && !regex
      rows.each_with_index.filter_map do |cells, index|
        text = cells.map(&:text).join.rstrip
        comparable = normalize && text.respond_to?(:unicode_normalize) ? text.unicode_normalize(:nfc) : text
        match = regex ? matcher.match(comparable) : comparable.index(matcher)
        next unless match

        range = if match.is_a?(MatchData)
          match.begin(0)...match.end(0)
        else
          match...(match + matcher.length)
        end
        {index: index, text: text, range: range}.freeze
      end.freeze
    rescue RegexpError => error
      raise ArgumentError, "invalid search pattern: #{error.message}"
    end

    def advance(count) = @total += count

    private

    def freeze_row(cells)
      row = cells.map do |cell|
        cell.frozen? && cell.text.frozen? ? cell : cell.dup.tap { |copy| copy.text = copy.text.dup.freeze }.freeze
      end
      row.instance_variable_set(:@wrapped, cells.instance_variable_get(:@wrapped))
      row.freeze
    end
  end
end
