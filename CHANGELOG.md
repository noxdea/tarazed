# Changelog

## 0.2.10 - 2026-12-30

- Tell whether a program runs in the shell with `PTY#busy?`, and which one with `PTY#foreground_process_name`, on Linux
  and macOS. They always returned `false` and `nil`, because Ruby has no `tcgetpgrp`.
- Wait for output on Windows as long as `read(timeout:)` and `pump(timeout:)` ask. They returned at once, so a loop
  around them kept a processor busy.
- Keep wide characters next to a side margin, or under the cursor, when text between the margins scrolls or columns are
  inserted or deleted. Only a character that the margin cuts goes away.
- Without a scrollback, print a long text at the top of an empty screen as elsewhere when the program set scroll
  margins or turned off automatic wrapping. It skipped the start of the text.

## 0.2.9 - 2026-12-28

- Lay wrapped lines out again when the width changes, in the scrollback too. A narrower terminal used to cut the end
  of long lines for good. `VT#resize` also moves recorded commands to their new rows.
- Keep a full line wrapping when only the height changes. The next character replaced its last one.
- Process output faster: plain and colored logs in about half of the time, Japanese text and full-screen programs in
  about a third.
- Fix an error on the second change of the width while a full-screen program covers a full line with the cursor at its end.
- Add left and right margins (`DECLRMM` and `DECSLRM`), which Neovim uses to scroll one of several panes side by side,
  and insert and delete columns (`DECIC`, `DECDC`, `DECBI`, and `DECFI`).
- Add `VT#theme=`, which lets the terminal answer programs that ask for its colors (OSC 4, 10, 11, and 12), as Neovim
  does to choose a light or dark scheme, and tells them when it changes (mode 2031). Programs can also change colors,
  which `VT#color` returns.
- Restore the title that a program saved (`CSI 22 t` and `CSI 23 t`), so that it does not stay after Vim ends, and the
  modes that it saved (`CSI ? s` and `CSI ? r`).
- Drop the control characters U+0080 to U+009F instead of putting them into cells.
- Keep the saved cursor of the alternate screen while the primary one is shown.
- Draw the control pictures of the DEC line drawing set (`b` to `e`, `h`, and `i`).

## 0.2.8 - 2026-12-24

- Add the first level of the Kitty keyboard protocol, so that programs can tell Shift+Enter from Enter, Ctrl+I from Tab, and Escape from the start of a sequence. The keys return to normal when a command finishes.
- Add `VT#on_clipboard`, which receives text that programs copy through OSC 52. It is off by default, and requests to read the clipboard get no answer.
- Report grapheme clustering (mode 2027) as always on.
- Track the cursor style that programs request (`DECSCUSR`) as `Grid#cursor_shape` and `Grid#cursor_blink`.
- Report the current rendition and cursor style through `DECRQSS`, which editors use to detect true color and styled underlines, and encode `:wheel_left` and `:wheel_right` mouse buttons.
- Security: Stop echoing program output in terminal replies. Printing a crafted file could type a command into the shell through the title report (`CSI 21 t`) or a rejected status request (`DECRQSS`).
- Security: Keep pasted text from reassembling the bracketed-paste end marker.
- Stop private and intermediate control sequences from acting as the plain sequence with the same final byte. Keyboard-protocol, graphics, and cursor-style probes no longer move the cursor or scroll the screen.
- Consume every ISO 2022 designation, end unterminated strings at the next escape, and drop control characters from OSC strings.
- Answer mode queries for supported modes that are off with "reset" instead of "not recognized", report the cursor relative to the origin in origin mode, and ignore device-attribute replies.
- Keep the cursor position on soft reset (`DECSTR`), keep ANSI and private modes apart, and clear the underline on `SGR 4:0`.
- Accept options on OSC 133 `A`, `B`, and `C` markers.
- Keep the cursor's line when the row count shrinks, instead of pushing the prompt into the scrollback while blank rows stay on screen.
- Give the primary and alternate screens separate saved cursors, and save the character sets with the cursor.
- Send lines to the scrollback when they scroll off the top above a fixed footer.
- Follow xterm for relative moves at scroll margins, oversized margins, pending wraps, `DECALN`, and the cursor column after inserting or deleting lines.
- Mark every row that text or the cursor reaches as damaged, including the row an automatic wrap moves to.
- Keep spaces at a soft wrap in selections and recorded command input, and stop joining a line that was erased.
- Report link columns by cell, normalize search queries like the searched text, and bound the combining marks stored in one cell.
- Keep reading a child's remaining output when it exits before a terminal reply reaches it.
- Parse typical output 3 to 12 times faster, and cut a full 80-column, 10,000-row scrollback from about 98 MiB to 6 MiB. Grid cells are now frozen and shared, as scrollback cells already were frozen, so assign a new `Cell` to a grid position instead of changing one in place.

## 0.2.7 - 2026-09-21

- Fix trusted RubyGems publishing for the terminal core.

## 0.2.6 - 2026-09-21

- Add terminal damage tracking, synchronized-output state, focus notifications, and scrollback search.

## 0.2.5 - 2026-09-19

- Keep open Windows ConPTY reads non-EOF while waiting for output.

## 0.2.4 - 2026-09-18

- Add an API to clear completed and in-progress command history.

## 0.2.3 - 2026-09-18

- Report the executable basename from string commands that include arguments.

## 0.2.2 - 2026-09-17

- Drain final Windows ConPTY output to EOF after the primary process exits without racing resize or close.

## 0.2.1 - 2026-09-16

- Report and cache natural Windows ConPTY process exit status through the cross-platform `PTY#status` API.

## 0.2.0 - 2026-09-16

- Track OSC 133 command boundaries, input, output rows, exit status, and OSC 7 working directories in bounded history.
- Add a pump-oriented `Tarazed::Session` API and shell integration snippets for bash, zsh, and fish.

## 0.1.0 - 2026-09-16

- Initial release.
