#!/usr/bin/env bash
# tests/screens-mend.sh — the workspaces mended when the screens change
# (vikix-screens-mend, vikix-heads-alike-p in commands.lisp), in a real
# StumpWM on a hidden screen.
#
#   StumpWM keeps one frame tree per head in every tile group, and a head
#   change that failed halfway (2026-11-04) leaves groups with too few: a
#   group short of a tree gets a frame for the head it lacks; one with too
#   many keeps its windows, pulled into its first frame, and loses the
#   extras; the heads compare by place and size, not identity.
#
# Needs what tests/lib/wm.sh needs (Xvfb, xdotool, alacritty, Vikix's
# StumpWM); skipped without.

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
here=$(cd "$(dirname "$0")/.." && pwd)
fail=0
. "$here/tests/lib/wm.sh"
wm_setup screens-mend
wm_start

# The heads compared by place and size.
check "the screen's heads should be alike X's" test "$(ask '(princ (if (vikix-heads-alike-p (screen-heads (current-screen)) (make-screen-heads (current-screen) (screen-root (current-screen)))) 1 0))')" = 1
check "and not a moved copy" test "$(ask '(let ((h (mapcar (function copy-head) (screen-heads (current-screen))))) (incf (head-x (first h)) 7) (princ (if (vikix-heads-alike-p h (screen-heads (current-screen))) 1 0)))')" = 0
check "nor one head more" test "$(ask '(princ (if (vikix-heads-alike-p (append (screen-heads (current-screen)) (screen-heads (current-screen))) (screen-heads (current-screen))) 1 0))')" = 0

# A sound desktop: nothing to mend.
check "a sound desktop needs no mending" test "$(ask '(princ (length (vikix-screens-mend (current-screen))))')" = 0

# A workspace short of its head's tree gets a frame for it.
ask '(gnew "mend")' >/dev/null
check "a workspace short of a tree is mended" test "$(ask '(let ((g (find-group (current-screen) "mend"))) (setf (tile-group-frame-tree g) nil) (princ (format nil "~{~a~^,~}|~a" (vikix-screens-mend (current-screen)) (length (tile-group-frame-tree g)))))')" = "mend|1"
check "with a frame in it to work in" test "$(ask '(let ((g (find-group (current-screen) "mend"))) (princ (if (and (= 1 (length (group-frames g))) (member (tile-group-current-frame g) (group-frames g))) 1 0)))')" = 1

# A workspace with a tree too many keeps its window, in its first frame.
win mended
check "the window is in the mend workspace" test "$(ask '(princ (if (find "mended" (group-windows (find-group (current-screen) "mend")) :key (function window-title) :test (function equal)) 1 0))')" = 1
check "a workspace with a tree too many is mended" test "$(ask '(let* ((g (find-group (current-screen) "mend")) (tree (tile-group-frame-tree g)) (w (find "mended" (group-windows g) :key (function window-title) :test (function equal))) (extra (copy-frame (first tree)))) (setf (frame-number extra) 99 (frame-window extra) w (window-frame w) extra (tile-group-frame-tree g) (append tree (list extra))) (princ (format nil "~{~a~^,~}|~a" (vikix-screens-mend (current-screen)) (length (tile-group-frame-tree g)))))')" = "mend|1"
check "its window pulled into the frame kept" test "$(ask '(let* ((g (find-group (current-screen) "mend")) (w (find "mended" (group-windows g) :key (function window-title) :test (function equal)))) (princ (if (and (member (window-frame w) (group-frames g)) (eq (frame-window (first (group-frames g))) w)) 1 0)))')" = 1

# A tree that isn't where its head is, or its size, is fitted to it, and
# the command says what it put right, then that nothing is left.
check "a tree off its head is fitted to it" test "$(ask '(let* ((g (find-group (current-screen) "mend")) (h (first (screen-heads (current-screen)))) (f (first (group-frames g)))) (setf (frame-x f) (+ (head-x h) 300) (frame-width f) (- (head-width h) 300)) (princ (format nil "~{~a~^,~}|~a|~a" (vikix-screens-mend (current-screen)) (= (tree-x (first (tile-group-frame-tree g))) (head-x h)) (= (tree-width (first (tile-group-frame-tree g))) (head-width h)))))')" = "mend|T|T"
check "the command puts a workspace right and says so" grep -q 'Put right: mend' <<<"$(ask '(let ((g (find-group (current-screen) "mend"))) (setf (tile-group-frame-tree g) (append (tile-group-frame-tree g) (list (copy-frame (first (group-frames g)))))) (vikix-screens-mend-now) (princ (screen-last-msg (current-screen))))')"
check "and then finds nothing left" grep -q 'nothing to put right' <<<"$(ask '(progn (vikix-screens-mend-now) (princ (screen-last-msg (current-screen))))')"
check "and the desktop still answers" test "$(ask '(princ (length (screen-groups (current-screen))))')" -ge 2

wm_report screens-mend "the heads compared by place and size; a sound desktop left alone; a workspace short of a tree given a frame, one with a tree too many trimmed with its window kept"
exit "$fail"
