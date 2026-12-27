<h1 align="center">Tarazed</h1>

<p align="center">
  <strong>Pure Ruby terminal emulator core</strong>
</p>

<p align="center">
  <a href="https://rubygems.org/gems/tarazed"><img src="https://img.shields.io/gem/v/tarazed.svg?colorB=319e8c" alt="Gem Version"></a>
  <a href="https://rubygems.org/gems/tarazed"><img src="https://img.shields.io/gem/dt/tarazed.svg" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/ruby-%3E%3D%203.1-ruby.svg" alt="Ruby Version">
  <a href="LICENSE.txt"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#quick-start">Quick Start</a> ·
  <a href="#pty-sessions">PTY Sessions</a> ·
  <a href="#command-history">Command History</a> ·
  <a href="#shell-integration">Shell Integration</a>
</p>

---

Tarazed is a pure Ruby terminal emulator core. It provides the
terminal cell grid, scrollback, VT parser, keyboard/mouse encoding, and a
POSIX or Windows ConPTY session without depending on an editor or UI toolkit.

## Features

- Unicode-aware cell grid with bounded scrollback, which lays long lines out again when the width changes
- Chunk-safe VT parsing for terminal controls, input, links, and selection
- Margins on all four sides, so that editors can scroll one of several panes
- Keyboard, mouse, bracketed-paste, and terminal-reply encoding
- POSIX PTY and 64-bit Windows ConPTY sessions behind one API
- OSC 133 command history and OSC 7 working-directory tracking
- Packaged shell integration for bash, zsh, and fish

## Installation

```bash
bundle add tarazed
```

Or run `gem install tarazed`.

Tarazed supports Ruby 3.1 and later.

## Quick Start

Feed arbitrary byte chunks into a `VT`; incomplete UTF-8 and control sequences
are retained until the next chunk.

```ruby
require "tarazed"

screen = Tarazed::Grid.new(columns: 80, rows: 24)
terminal = Tarazed::VT.new(screen)
terminal.feed("\e[32mready\e[0m\r\n")
puts screen.text
```

A renderer reads `screen.cells`, redraws the rows in `screen.damage_rows`, and
calls `screen.clear_damage`. Cells are frozen and shared. `cursor_shape`
(`:block`, `:underline`, or `:bar`) and `cursor_blink` hold the cursor style a
program asked for, and are `nil` until it asks.

## Resizing

`terminal.resize(columns:, rows:)` lays wrapped lines out again, so no text is lost
when a window becomes narrower and then wider. This covers the primary screen and
the last 10,000 rows of the scrollback; older rows keep their width. Rows of the
scrollback can be shorter or longer than `screen.columns`.

With [shell integration](#shell-integration), the prompt is cut instead, because the
shell draws it again, and `commands` move with their rows. A `PTY` or `Session` does
all of this in its own `resize`.

## Keys

`terminal.key("enter", shift: true)` returns the bytes for a key press. Programs
can turn on the first level of the
[Kitty keyboard protocol](https://sw.kovidgoyal.net/kitty/keyboard-protocol/),
which tells Shift+Enter from Enter and Ctrl+I from Tab. `key` then encodes such keys
in that protocol. Keys that type text are not affected. `disambiguate_keys?` tells
whether a program has asked for it.

## Clipboard

Programs such as Vim, tmux, and Git tools copy text through `OSC 52`, also over
SSH. The terminal ignores these requests until you allow them:

```ruby
terminal.on_clipboard = ->(text) { my_clipboard.write(text) }
```

Any program output can then replace the clipboard, including a file that you print,
so make this a choice of your users. Text is valid UTF-8 of at most 12 KiB. The
terminal never answers a request to read the clipboard.

## Colors

Neovim, bat, and other programs ask for the background color to choose a light
or dark scheme. The terminal answers once it knows the colors you draw with:

```ruby
terminal.theme = {foreground: [220, 220, 220], background: [30, 30, 30], 1 => [205, 49, 49]}
```

The keys are the color numbers 0 to 255, `:foreground`, `:background`, and `:cursor`;
the default is the palette of xterm. Set the theme again when it changes, and programs
that asked for it (mode 2031) follow. Programs can also change colors. Draw with
`terminal.color(:background)` or `terminal.color(cell.foreground)` to follow them.

## PTY Sessions

`Tarazed::PTY` owns a child process and feeds its output into the same grid.
It uses a POSIX PTY on macOS and Linux and ConPTY on 64-bit Windows:

```ruby
terminal = Tarazed::PTY.new(command: ["/bin/sh"], columns: 80, rows: 24)
terminal.write("printf 'hello\\n'\r")
terminal.read(timeout: 0.1)
puts terminal.status.exitstatus if !terminal.alive? && terminal.status
terminal.close
```

ConPTY requires a supported 64-bit Windows release and does not fall back to a
pipe-only console. After natural process exit, `status` provides `exited?`,
`exitstatus`, `success?`, and `termsig` on every platform.

## Command History

`Tarazed::Session` adds a pump-oriented API and bounded OSC 133 command
history. Command rows and output ranges use stable absolute history rows, and
OSC 7 updates the session working directory:

```ruby
session = Tarazed::Session.new(command: ["/bin/bash"], columns: 80, rows: 24)
session.pump(timeout: 0.05)
session.commands.each do |command|
  puts "#{command.exit_status}: #{command.input} (#{command.cwd})"
end
session.close
```

## Shell Integration

Shell integration snippets for bash, zsh, and fish are packaged with the gem.
An embedding application can inject one into a new interactive shell with
`Tarazed::ShellIntegration.read(:bash)` (or `:zsh` / `:fish`). The snippets
emit prompt, input, execution, and completion markers without changing the
visible prompt.

## Development

```bash
bundle install
bundle exec rake test
bundle exec rbs -I sig validate
BUDGET=1 bundle exec rake bench
gem build --strict tarazed.gemspec
```

## Contributing

Bug reports and pull requests are welcome at https://github.com/noxdea/tarazed.

## License

Tarazed is available under the [MIT License](LICENSE.txt).
