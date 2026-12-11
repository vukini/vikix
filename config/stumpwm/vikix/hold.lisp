;;;; hold.lisp — keep the other screens as they are while the workspace
;;;; changes on this one (Super+Ctrl+k).
;;;;
;;;; StumpWM's workspace covers every screen, so changing workspace changes
;;;; them all. Super+Ctrl+k holds every screen but the one you are on: from
;;;; then on what those screens show goes with you from workspace to
;;;; workspace, so they look still. Super+Ctrl+k again lets them go: their
;;;; windows stay on the workspace you are on then.
;;;;
;;;; How: a tile workspace keeps one frame tree per screen. Just before a
;;;; switch (switch-to-group is wrapped), a held screen's tree and the
;;;; windows in it are exchanged between workspaces, so that they are in
;;;; the workspace about to be shown. They were on screen and stay on
;;;; screen: nothing is unmapped, nothing blinks. What the other workspace
;;;; had on that screen waits at the hold's "home" (the workspace the hold
;;;; began on) and is given back when you leave: every workspace keeps its
;;;; own, except the one you are on (it shows the held windows) and home
;;;; (it minds what yours had there).
;;;;
;;;; Only plain tile workspaces take part: on a strip (Viri) or a floating
;;;; workspace the held windows wait where they were, and come along again
;;;; at the next tile workspace. Floating windows are not carried.

(in-package :stumpwm)

(defvar *vikix-holds* nil
  "The held screens: a list of (HEAD-NUMBER HOME AT). HOME is the workspace
the hold began on, AT the one the held windows are in now.")

(defun vikix-hold-plain-p (group)
  "Is GROUP a workspace whose screens can be exchanged: tiles, not a strip?"
  (and (eq (type-of group) 'tile-group)
       ;; not the hidden ones (".drop", ".drawer"): nobody looks at those
       (not (eql 0 (position #\. (group-name group))))
       (not (viri-group-p group))
       (= (length (tile-group-frame-tree group)) (length (group-heads group)))))

(defun vikix-hold-tree-frames (tree)
  (tree-accum-fn tree 'nconc 'list))

(defun vikix-hold-swap (a b head)
  "Exchange HEAD's frame tree, and the windows in it, between workspaces A and B."
  (unless (eq a b)
    (let* ((ta (tile-group-frame-head a head))
           (tb (tile-group-frame-head b head))
           (fa (vikix-hold-tree-frames ta))
           (fb (vikix-hold-tree-frames tb))
           (wa (remove-if-not (lambda (w) (member (window-frame w) fa)) (group-tile-windows a)))
           (wb (remove-if-not (lambda (w) (member (window-frame w) fb)) (group-tile-windows b))))
      (flet ((settle (group gone come frames windows)
               ;; GROUP lost the frames GONE and their windows, and gets the
               ;; tree COME with FRAMES and WINDOWS.
               (setf (tile-group-frame-head group head) come)
               (let ((others (remove-if (lambda (f) (member f frames)) (group-frames group))))
                 (dolist (f frames)
                   (when (find (frame-number f) others :key #'frame-number)
                     (setf (frame-number f) (find-free-frame-number group)))))
               ;; Its current frame went with the tree: one on another
               ;; screen rather, so the focus doesn't jump to the held one.
               (when (member (tile-group-current-frame group) gone)
                 (setf (tile-group-current-frame group)
                       (or (find-if-not (lambda (f) (member f frames)) (group-frames group))
                           (first frames))))
               (when (member (tile-group-last-frame group) gone)
                 (setf (tile-group-last-frame group) nil))
               (dolist (w windows)
                 (when (find (window-number w) (group-windows group) :key #'window-number)
                   (setf (window-number w) (find-free-window-number group)))
                 (setf (window-group w) group
                       (group-windows group) (append (group-windows group) (list w)))
                 (xlib:change-property (window-xwin w) :_NET_WM_DESKTOP
                                       (list (netwm-group-id group)) :cardinal 32))))
        (setf (group-windows a) (remove-if (lambda (w) (member w wa)) (group-windows a))
              (group-windows b) (remove-if (lambda (w) (member w wb)) (group-windows b)))
        (settle a fa tb fb wb)
        (settle b fb ta fa wa)))))

(defun vikix-hold-carry (new)
  "Before NEW is shown: bring each held screen's windows into it."
  (let* ((screen (group-screen new))
         (groups (screen-groups screen))
         (cur (screen-current-group screen)))
    (unless (eq new cur)
      (setf *vikix-holds*
            (loop for (number home at) in *vikix-holds*
                  for head = (find number (screen-heads screen) :key #'head-number)
                  when head
                    collect (progn
                              (unless (member at groups) (setf at cur))
                              (unless (member home groups) (setf home at))
                              (when (and (vikix-hold-plain-p new) (vikix-hold-plain-p at)
                                         (vikix-hold-plain-p home))
                                (vikix-hold-swap at home head)   ; AT gets its own back
                                (vikix-hold-swap home new head)  ; NEW gets the held ones
                                (setf at new))
                              (list number home at)))))))

(defun vikix-hold-switch (switch new &rest more)
  "switch-to-group, the held screens brought along first. A mistake here
must never stop the switch itself."
  (when *vikix-holds*
    (handler-case (vikix-hold-carry new)
      (error (e)
        (setf *vikix-holds* nil)
        (message "^1Hold screen: let go after an error:^n ~a" e))))
  (apply switch new more))

(sb-int:unencapsulate 'switch-to-group 'vikix-hold)
(sb-int:encapsulate 'switch-to-group 'vikix-hold 'vikix-hold-switch)

(defcommand vikix-hold-screens () ()
  "Hold every screen but this one while the workspace changes; again, let them go."
  (let* ((group (current-group))
         (here (current-head group)))
    (cond (*vikix-holds*
           (setf *vikix-holds* nil)
           (message "Screens let go: their windows stay on workspace ~a" (group-name group)))
          ((not (rest (group-heads group)))
           (message "Hold screen: there is one screen only"))
          ((not (vikix-hold-plain-p group))
           (message "Hold screen: start it from a tile workspace, not a strip"))
          (t
           (setf *vikix-holds*
                 (loop for head in (group-heads group)
                       unless (eq head here)
                         collect (list (head-number head) group group)))
           (message "Holding the other ~[~;screen: it stays~:;~:*~d screens: they stay~] as you change workspace here"
                    (length *vikix-holds*)))))
  (update-all-mode-lines))
