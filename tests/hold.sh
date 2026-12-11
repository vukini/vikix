#!/usr/bin/env bash
# tests/hold.sh — the other screens held still (hold.lisp), in a real
# StumpWM on a hidden screen made to think it has two.
#
#   Super+Ctrl+k holds the screen you are not on: at a change of workspace
#   its windows come along, never unmapped, and what the new workspace had
#   there waits at the hold's home and is given back when you leave; the
#   focus stays on your screen; splits come along; a reload keeps the hold
#   and wraps nothing twice; many changes in a row; on a strip the held
#   windows wait and come along at the next tile workspace; title bars;
#   the key again lets go, the windows staying where you are; a carried
#   window closes cleanly; the bar says "(screens held)"; one screen only,
#   said. After each step every workspace is whole (one tree a screen,
#   numbers used once, each window's frame its workspace's own).
#
# Needs Xvfb, xdotool, alacritty and Vikix's own StumpWM, as viri does;
# without them it says so and stops there. Its own screen, port and home.

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
export DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/test-bus   # nor its notifications
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
here=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib/wm.sh
. "$here/tests/lib/wm.sh"
wm_setup hold
cat > "$t/helpers.lisp" <<'L'
(in-package :stumpwm)
(defun tw (title) (find title (screen-windows (current-screen)) :key #'window-title :test #'equal))
(defun tg (name) (find-group (current-screen) name))
(defun st (title)
  "group|head index of its frame|map state"
  (let* ((w (tw title)) (g (window-group w)))
    (format nil "~a|~a|~a" (group-name g)
            (position-if (lambda (h) (member (window-frame w) (head-frames g h))) (group-heads g))
            (xlib:window-map-state (window-parent w)))))
(defun sane ()
  "Every group: one tree a head, frame and window numbers unique, each tile window's frame in its group, frames' windows in the group, current frame in the group, no unmap debt."
  (let ((bad nil))
    (dolist (g (screen-groups (current-screen)))
      (when (eq (type-of g) 'tile-group)
        (let ((frames (group-frames g)) (wins (group-windows g)))
          (unless (= (length (tile-group-frame-tree g)) (length (group-heads g))) (push (list (group-name g) :trees) bad))
          (unless (= (length frames) (length (remove-duplicates (mapcar #'frame-number frames)))) (push (list (group-name g) :frame-numbers) bad))
          (unless (= (length wins) (length (remove-duplicates (mapcar #'window-number wins)))) (push (list (group-name g) :window-numbers) bad))
          (unless (member (tile-group-current-frame g) frames) (push (list (group-name g) :current-frame) bad))
          (when (= (length (tile-group-frame-tree g)) (length (group-heads g)))
            (loop for tree in (tile-group-frame-tree g) for h in (group-heads g) for i from 0
                  unless (and (= (tree-x tree) (head-x h)) (= (tree-width tree) (head-width h)))
                    do (push (list (group-name g) :tree-off-head i (tree-x tree) (tree-width tree)) bad)))
          (dolist (f frames) (when (and (frame-window f) (not (member (frame-window f) wins))) (push (list (group-name g) :frame-window (window-title (frame-window f))) bad)))
          (dolist (w wins)
            (unless (eq (window-group w) g) (push (list (group-name g) :window-group (window-title w)) bad))
            (when (and (typep w 'tile-window) (not (member (window-frame w) frames))) (push (list (group-name g) :window-frame (window-title w)) bad))
            (unless (zerop (window-unmap-ignores w)) (push (list (group-name g) :unmap-ignores (window-title w) (window-unmap-ignores w)) bad))))))
    (if bad (format nil "~s" bad) "ok")))
(defun on-head (n) (let ((g (current-group))) (focus-frame g (first (head-frames g (nth n (group-heads g)))))))
(defun go-to (name) (switch-to-group (tg name)) (group-name (current-group)))
L
wm_start
is() { local what=$1 want=$2 got; got=$(ask "$3"); [ "$got" = "$want" ] || { echo "FAIL: $what: wanted '$want', got '$got'"; fail=1; }; }
ask "(load \"$t/helpers.lisp\")" >/dev/null

# One screen: nothing to hold, and said.
ask '(run-commands "vikix-hold-screens")' >/dev/null
is "one screen: nothing held" 0 '(princ (length *vikix-holds*))'

# Two screens side by side: Xvfb has one, so StumpWM is told what X would
# say of two, and its own head refresh makes them.
ask '(progn (defun make-screen-randr-heads (root) (declare (ignore root)) (list (make-head :number 0 :x 0 :y 0 :width 640 :height 800 :window nil) (make-head :number 1 :x 640 :y 0 :width 640 :height 800 :window nil))) (run-commands "refresh-heads") (resize-head 0 0 0 640 800) (princ (length (screen-heads (current-screen)))))' >/dev/null
sleep 1
is "two heads" 2 '(princ (length (screen-heads (current-screen))))'
ask '(go-to "1")' >/dev/null; ask '(on-head 0)' >/dev/null; win main1; ask '(on-head 1)' >/dev/null; win ext1
ask '(go-to "2")' >/dev/null; ask '(on-head 0)' >/dev/null; win main2; ask '(on-head 1)' >/dev/null; win ext2
ask '(go-to "3")' >/dev/null; ask '(on-head 0)' >/dev/null; win main3
ask '(go-to "1")' >/dev/null; ask '(on-head 0)' >/dev/null; sleep 0.5
is "start: ext1" "1|1|VIEWABLE" '(princ (st "ext1"))'
is "start: main1" "1|0|VIEWABLE" '(princ (st "main1"))'
is "start: ext2 hidden" "2|1|UNMAPPED" '(princ (st "ext2"))'
is "start sane" ok '(princ (sane))'
ask '(run-commands "vikix-hold-screens")' >/dev/null
is "one hold" 1 '(princ (length *vikix-holds*))'
is "the bar says so" T '(princ (and (search "(screens held)" (vikix-mode-line-groups (head-mode-line (current-head)))) t))'
is "the key is bound" "vikix-hold-screens" '(princ (lookup-key *top-map* (kbd "s-C-k")))'
ask '(go-to "2")' >/dev/null; sleep 0.6
is "on 2: ext1 came along, still shown" "2|1|VIEWABLE" '(princ (st "ext1"))'
is "on 2: ext2 waits at home" "1|1|UNMAPPED" '(princ (st "ext2"))'
is "on 2: main2 shown" "2|0|VIEWABLE" '(princ (st "main2"))'
is "on 2: main1 hidden" "1|0|UNMAPPED" '(princ (st "main1"))'
is "on 2 sane" ok '(princ (sane))'
is "focus is on the main screen" main2 '(princ (window-title (current-window)))'
ask '(go-to "3")' >/dev/null; sleep 0.6
is "on 3: ext1" "3|1|VIEWABLE" '(princ (st "ext1"))'
is "on 3: ext2 back on 2" "2|1|UNMAPPED" '(princ (st "ext2"))'
is "on 3 sane" ok '(princ (sane))'
ask '(go-to "1")' >/dev/null; sleep 0.6
is "home: ext1" "1|1|VIEWABLE" '(princ (st "ext1"))'
is "home: ext2 on 2" "2|1|UNMAPPED" '(princ (st "ext2"))'
is "home sane" ok '(princ (sane))'
# a split and a second window on the held screen
ask '(on-head 1)' >/dev/null; ask '(run-commands "hsplit")' >/dev/null; ask '(run-commands "fnext")' >/dev/null; win ext1b; ask '(on-head 0)' >/dev/null
is "split: ext1b on held screen" "1|1|VIEWABLE" '(princ (st "ext1b"))'
ask '(go-to "2")' >/dev/null; sleep 0.6
is "split carried: ext1" "2|1|VIEWABLE" '(princ (st "ext1"))'
is "split carried: ext1b" "2|1|VIEWABLE" '(princ (st "ext1b"))'
is "split carried: two frames on that screen" 2 '(princ (length (head-frames (current-group) (second (group-heads (current-group))))))'
is "split sane" ok '(princ (sane))'
# a reload keeps the hold, and wraps the switch once only
ask '(loadrc)' >/dev/null; sleep 1
is "hold kept over a reload" 1 '(princ (length *vikix-holds*))'
ask '(go-to "3")' >/dev/null; sleep 0.6
is "after reload: ext1" "3|1|VIEWABLE" '(princ (st "ext1"))'
is "after reload: ext2 on 2" "2|1|UNMAPPED" '(princ (st "ext2"))'
is "after reload sane" ok '(princ (sane))'
# many switches in a row
ask '(dotimes (i 12) (go-to (elt (list "1" "2" "3" "4") (mod i 4))))' >/dev/null; sleep 0.8
is "after 12 switches (on 4): ext1" "4|1|VIEWABLE" '(princ (st "ext1"))'
is "after 12 switches: ext2 on 2" "2|1|UNMAPPED" '(princ (st "ext2"))'
is "after 12 switches sane" ok '(princ (sane))'
# a strip workspace: the held windows wait, and come along afterwards
ask '(go-to "4")' >/dev/null; ask '(on-head 0)' >/dev/null
ask '(run-commands "vikix-hold-screens")' >/dev/null   # let go, to make 5 a strip with nothing held on it
is "let go before the strip" 0 '(princ (length *vikix-holds*))'
ask '(go-to "5")' >/dev/null; ask '(run-commands "vikix-viri on")' >/dev/null; sleep 0.5
is "5 is a strip" T '(princ (viri-group-p (tg "5")))'
ask '(go-to "4")' >/dev/null; ask '(on-head 0)' >/dev/null; ask '(run-commands "vikix-hold-screens")' >/dev/null
is "held again on 4" 1 '(princ (length *vikix-holds*))'
ask '(go-to "5")' >/dev/null; sleep 0.6
is "on a strip: ext1 waits on 4" "4|1|UNMAPPED" '(princ (st "ext1"))'
ask '(go-to "2")' >/dev/null; sleep 0.6
is "after the strip: ext1 on 2" "2|1|VIEWABLE" '(princ (st "ext1"))'
is "after the strip: ext2 at home (4)" "4|1|UNMAPPED" '(princ (st "ext2"))'
is "after the strip sane" ok '(princ (sane))'
# title bars on: the held windows keep theirs
ask '(run-commands "vikix-titlebars")' >/dev/null 2>&1 || true; sleep 0.5
ask '(go-to "3")' >/dev/null; sleep 0.6
is "title bars: ext1 on 3" "3|1|VIEWABLE" '(princ (st "ext1"))'
is "title bars sane" ok '(princ (sane))'
# let go: the windows stay here
ask '(go-to "3")' >/dev/null; sleep 0.5
ask '(run-commands "vikix-hold-screens")' >/dev/null
is "let go" 0 '(princ (length *vikix-holds*))'
is "the bar says no more" NIL '(princ (search "(screens held)" (vikix-mode-line-groups (head-mode-line (current-head)))))'
ask '(go-to "2")' >/dev/null; sleep 0.6
is "let go: ext1 stays on 3, hidden" "3|1|UNMAPPED" '(princ (st "ext1"))'
is "let go sane" ok '(princ (sane))'
# closing a window that was carried
ask '(go-to "3")' >/dev/null; ask '(on-head 0)' >/dev/null; ask '(run-commands "vikix-hold-screens")' >/dev/null; ask '(go-to "4")' >/dev/null; sleep 0.5
ask '(delete-window (tw "ext1b"))' >/dev/null; sleep 1
is "a carried window closed" NIL '(princ (tw "ext1b"))'
is "after the close sane" ok '(princ (sane))'
is "still answers" 3 '(princ (+ 1 2))'
wm_report hold "the other screens held across workspaces, given back, let go"
exit "$fail"
