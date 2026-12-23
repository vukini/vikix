;;; vikix-office.el --- Tasks and agents in their own frame, or your terminal -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'json)
(require 'button)
(require 'subr-x)
(require 'seq)
(require 'widget)
(require 'wid-edit)

(defvar vikix-office-command
  (list (expand-file-name "../../bin/vikix-agents"
                          (file-name-directory (or load-file-name buffer-file-name))))
  "Backend command, as an argument list; tests use a stand-in.")
(defvar vikix-office-interval 10)
(defvar vikix-office-timeout 45)
(defvar vikix-office-snapshot-versions '(1 2)
  "The versions of `vikix agents office --json' this page reads (lib/office.py
writes the current one; 2 brought the task records, 2026-10-13). One it
doesn't know is refused with its number: this file and the backend come
from the same checkout, so the page is stale, and Emacs loads it again.")
(defvar-local vikix-office--data nil)
(defvar-local vikix-office--selected nil)
(defvar-local vikix-office--fresh nil
  "The next draw is of another page: it starts at the top, point on the
row selected.")
(defvar-local vikix-office--shows nil
  "The desk pane's: the selection its page was last drawn for.")
(defvar-local vikix-office--detail nil)
(defvar-local vikix-office--owner nil)
(defvar-local vikix-office--frame nil)
(defvar-local vikix-office--own-frame nil)
(defvar-local vikix-office--windows nil)
(defvar-local vikix-office--timer nil)
(defvar-local vikix-office--process nil)
(defvar-local vikix-office--action nil)
(defvar-local vikix-office--closed nil)
(defvar-local vikix-office--said nil
  "The last action's answer (Pause, Go, Test, Tell…), kept in the header line
over the refreshes that follow, so it is seen; g drops it.")

;; What a desk's terminal needs of you, in the desktop's three colours
;; (agents.lisp: the bar's window list and the title bar show the same):
;; the agent asks, its desk is released and the branch waits for gup, that
;; is pushed and the terminal can go. The colours are the theme's
;; (agent_asks, agent_released, agent_pushed in the palette `vikix theme'
;; writes, read at each draw so a theme change is followed); without a
;; palette, Emacs's own warning, success and constant faces, which every
;; theme sets for light and dark.
(defgroup vikix-office nil "The Office: tasks, desks and agents." :group 'applications)
(defface vikix-office-asks '((t :inherit warning))
  "A desk whose agent waits for you." :group 'vikix-office)
(defface vikix-office-released '((t :inherit success))
  "A desk released, its branch not pushed yet: gup." :group 'vikix-office)
(defface vikix-office-pushed '((t :inherit font-lock-constant-face))
  "A desk released and pushed: its terminal can be closed." :group 'vikix-office)
(defun vikix-office--attention-face (kind)
  "The face for KIND (\"asks\", \"gup\", \"close\"), or nil."
  (pcase kind ("asks" 'vikix-office-asks) ("gup" 'vikix-office-released) ("close" 'vikix-office-pushed)))
(defun vikix-office--attention-colours ()
  "Give the three faces the desktop's colours, from the theme's palette when
`vikix-theme-palette' (vikix-theme.el) is loaded and has them."
  (when (fboundp 'vikix-theme-palette)
    (let ((palette (ignore-errors (vikix-theme-palette))))
      (pcase-dolist (`(,face ,key ,fallback) '((vikix-office-asks "agent_asks" "color3")
                                               (vikix-office-released "agent_released" "color2")
                                               (vikix-office-pushed "agent_pushed" "color6")))
        (let ((colour (or (cdr (assoc key palette)) (cdr (assoc fallback palette)))))
          (when (and colour (not (equal colour (face-foreground face nil t))))
            (set-face-attribute face nil :foreground colour)))))))

;; The Office's pages. The first is the board (phase 4 of
;; plans/DESIGN-office-tasks.md, 2026-10-16): Needs attention, Running,
;; Queue, Blocked and Completed, a row a task, numbered so 1..5 jump to
;; them. The second (K) is the desks standing empty and the ones closed
;; today; the third (A) the Archive, the records of worktrees gone and the
;; plans done. The sections and their rows come from the backend's board
;; (`board' in the snapshot: lib/office.py's board, the one reading the
;; text board and the MCP tool share); a snapshot without one (a page
;; older than its backend) is read from the desks' groups instead, so the
;; Office still works where a part isn't there.
(defvar-local vikix-office--page 'desks
  "The page shown: `desks' (the board), `parked' (the desks standing empty, the closed) or `archive'.")
(defvar-local vikix-office--sort "launch"
  "The order of Running and Completed: one of the board's sorts (s cycles them).")
(defvar-local vikix-office--history nil
  "Whether the task's history is drawn on its page (h toggles it).")
(defconst vikix-office--page-sections
  '((desks . ("Running" "Queue" "Blocked" "Completed"))
    (parked . ("Desks" "Closed"))
    (archive . ("Archived")))
  "Each page's sections, in the order their boxes are drawn; Needs attention is the board's first box.")
(defconst vikix-office--section-numbers
  '(("Needs attention" . 1) ("Running" . 2) ("Queue" . 3) ("Blocked" . 4) ("Completed" . 5))
  "The board's sections by their key.")
(defconst vikix-office--sorts '("launch" "newest" "created" "activity" "priority" "status" "project" "provider"))
(defconst vikix-office--sort-words
  '(("launch" . "launch order, oldest first") ("newest" . "newest launch first") ("created" . "when created")
    ("activity" . "last activity first") ("priority" . "priority") ("status" . "status") ("project" . "project")
    ("provider" . "provider")))
(defconst vikix-office--group-sections
  '(("Needs you" . "Running") ("Testing" . "Running") ("Working" . "Running") ("Finished" . "Completed")
    ("Parked" . "Desks") ("Closed" . "Closed"))
  "A desk's group read into a section, for a snapshot without a board.")
(defun vikix-office--board-sections (&optional data)
  "The board's sections in DATA (the buffer's when nil): the backend's, or,
without one, the desks' groups read into them, a row a desk."
  (let* ((data (or data vikix-office--data)) (board (alist-get 'board data)))
    (if board (alist-get 'sections board)
      (mapcar (lambda (name)
                `((name . ,name)
                  (rows . ,(cl-loop for r in (alist-get 'desks data)
                                    when (equal (cdr (assoc (alist-get 'group r) vikix-office--group-sections)) name)
                                    collect `((kind . "desk") (id . ,(alist-get 'id r)) (desk . ,(alist-get 'id r))
                                              (task . "") (section . ,name) (title . ,(alist-get 'title r)))))))
              '("Running" "Queue" "Blocked" "Completed" "Desks" "Closed")))))
(defun vikix-office--section-rows (name &optional data)
  "The rows of the section NAME, in the sort chosen for Running and
Completed; Archived's are the snapshot's archive, a row a record."
  (let ((rows (if (equal name "Archived")
                  (mapcar (lambda (r) `((kind . "desk") (id . ,(alist-get 'id r)) (desk . ,(alist-get 'id r)) (task . "")
                                        (section . "Archived") (title . ,(alist-get 'title r))))
                          (alist-get 'archive (or data vikix-office--data)))
                (alist-get 'rows (cl-find name (vikix-office--board-sections data)
                                          :key (lambda (x) (alist-get 'name x)) :test #'equal)))))
    (if (and (member name '("Running" "Completed")) (not (equal vikix-office--sort "launch")))
        (vikix-office--sorted rows vikix-office--sort)
      rows)))
(defun vikix-office--sorted (rows key)
  "ROWS in KEY's order, from the sort fields the board gives each row
\(a row without them keeps its place): launch order, newest first,
created, last activity, priority, status, project, provider."
  (let* ((field (lambda (r k) (alist-get (intern k) (alist-get 'sort r))))
         (number (lambda (v) (if (numberp v) v 0)))
         (less (pcase key
                 ("newest" (lambda (a b) (> (funcall number (funcall field a "launch")) (funcall number (funcall field b "launch")))))
                 ((or "created" "activity") (lambda (a b) (> (funcall number (funcall field a key)) (funcall number (funcall field b key)))))
                 ("priority" (lambda (a b) (< (funcall number (funcall field a key)) (funcall number (funcall field b key)))))
                 (_ (lambda (a b) (string< (format "%s" (or (funcall field a key) "")) (format "%s" (or (funcall field b key) ""))))))))
    (if (cl-every (lambda (r) (alist-get 'sort r)) rows)
        (sort (copy-sequence rows) less)   ; sort is stable: a tie keeps launch order
      rows)))
(defun vikix-office--page-rows (page &optional data)
  "The rows of PAGE in DATA (the buffer's data when nil): the board's rows
of its sections; the archive's its records."
  (apply #'append (mapcar (lambda (name) (vikix-office--section-rows name data))
                          (alist-get page vikix-office--page-sections))))

(defun vikix-office--get (key object) (alist-get key object))
(defun vikix-office--text (value) (if (stringp value) value (format "%s" (or value "unknown"))))
(defun vikix-office--one-line (value)
  (replace-regexp-in-string "[\n\r\t]+" " " (vikix-office--text value)))
(defun vikix-office--time (value)
  (if (numberp value) (format-time-string "%Y-%m-%d %H:%M" (seconds-to-time value)) "time unknown"))
(defun vikix-office--clock (value)
  (if (numberp value) (format-time-string "%H:%M" (seconds-to-time value)) "?"))
(defun vikix-office--owner-buffer ()
  (if (buffer-live-p vikix-office--owner) vikix-office--owner (current-buffer)))
(defun vikix-office--rows ()
  "The rows of the page shown."
  (vikix-office--page-rows vikix-office--page))
(defun vikix-office--folder-p (row)
  "ROW is a plain folder agents run in (an agent started in ~), not a desk."
  (equal (alist-get 'kind row) "folder"))
(defun vikix-office--no-repository-p (row)
  "ROW is a desk that is no git repository (a project that is a folder of notes)."
  (eq (alist-get 'no_repository row) t))
(defun vikix-office--done-waits-p (row)
  "ROW's task is accepted and waits for a release that can't come: Done ends it."
  (equal (alist-get 'value (alist-get 'status (alist-get 'task_record row))) "ready for release"))
(defun vikix-office--desk (id)
  "The desk row ID among the snapshot's desks and archive, or nil."
  (cl-find id (append (alist-get 'desks vikix-office--data) (alist-get 'archive vikix-office--data))
           :key (lambda (r) (alist-get 'id r)) :test #'equal))
(defun vikix-office--row ()
  "The desk row selected; nil for a task row with no desk (a task not yet at one)."
  (vikix-office--desk vikix-office--selected))
(defun vikix-office--board-row ()
  "The board row selected, on the page shown."
  (cl-find vikix-office--selected (vikix-office--rows) :key (lambda (r) (alist-get 'id r)) :test #'equal))
(defun vikix-office--task ()
  "The task record selected: the desk's, or the one the row names (task:ID)."
  (let ((r (vikix-office--row)) (b (vikix-office--board-row)))
    (or (and r (alist-get 'task_record r))
        (let ((id (or (alist-get 'task b)
                      (and (stringp vikix-office--selected) (string-prefix-p "task:" vikix-office--selected)
                           (substring vikix-office--selected 5)))))
          (and id (not (equal id ""))
               (cl-find id (alist-get 'tasks vikix-office--data) :key (lambda (x) (alist-get 'id x)) :test #'equal))))))
(defun vikix-office--position (id)
  "Find ID by value: each JSON refresh creates new string objects."
  (let ((position (point-min)))
    (while (and (< position (point-max))
                (not (equal (get-text-property position 'office-id) id)))
      (setq position (next-single-property-change position 'office-id nil (point-max))))
    (and (< position (point-max)) position)))
(defun vikix-office--notice (text)
  (setq header-line-format (concat "  " (replace-regexp-in-string "%" "%%" text)))
  (force-mode-line-update))
(defun vikix-office--status (text)
  "The refresh's notice: the last action's answer first, while one is kept."
  (vikix-office--notice (if vikix-office--said (concat vikix-office--said " · " text) text)))

(defun vikix-office--request (args slot done &optional input)
  "Run ARGS without a shell, INPUT on its stdin when given. DONE receives output or an error string."
  (let* ((owner (current-buffer)) (output (generate-new-buffer " *Office response*"))
         (stderr (generate-new-buffer " *Office error*")) process)
    (condition-case err
        (setq process
              (make-process
               :name "Office backend" :buffer output :stderr stderr :noquery t
               :connection-type 'pipe :command (append vikix-office-command args)
               :sentinel
               (lambda (p _event)
                 (when (memq (process-status p) '(exit signal))
                   (when-let* ((timer (process-get p 'timeout))) (cancel-timer timer))
                   (unwind-protect
                       (when (buffer-live-p owner)
                         (with-current-buffer owner
                           (when (eq (symbol-value slot) p) (set slot nil))
                           (unless vikix-office--closed
                             (funcall done
                                      (with-current-buffer output (buffer-string))
                                      (unless (and (eq (process-status p) 'exit) (= (process-exit-status p) 0))
                                        (if (process-get p 'timed-out) "Backend timed out"
                                          (concat "Backend failed: "
                                                  (with-current-buffer stderr (buffer-string)))))))))
                     (when (buffer-live-p output) (kill-buffer output))
                     (when (buffer-live-p stderr) (kill-buffer stderr)))))))
      (error (kill-buffer output) (kill-buffer stderr)
             (funcall done "" (error-message-string err))))
    (when process
      (set slot process)
      ;; The backend may end before it reads (a refusal): then the pipe is anyone's, and the sentinel says.
      (when input
        (ignore-errors (process-send-string process input) (process-send-eof process)))
      (process-put process 'timeout
                   (run-at-time vikix-office-timeout nil
                                (lambda ()
                                  (when (process-live-p process)
                                    (process-put process 'timed-out t)
                                    (delete-process process))))))
    process))

(defun vikix-office--failure (message)
  (when vikix-office--data
    (setf (alist-get 'live_known vikix-office--data) :false)
    (dolist (row (append (alist-get 'desks vikix-office--data) (alist-get 'archive vikix-office--data)))
      (setf (alist-get 'live_known row) :false))
    (vikix-office--render))
  (vikix-office--notice (concat message " — previous data retained; activity unknown")))

(defun vikix-office-refresh ()
  "Refresh asynchronously, keeping the last successful view on failure."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (when (called-interactively-p 'interactive) (setq vikix-office--said nil))
    (unless (or vikix-office--closed (process-live-p vikix-office--process)
                (process-live-p vikix-office--action))
      (vikix-office--status "Refreshing…  g refresh · RET page · 1..5 section · s sort · h history · T new task · N new desk · w worker · a go to agent · y accept · b send back · D answer · q close Office")
      (vikix-office--request
       '("office" "--json" "--notify") 'vikix-office--process
       (lambda (output error)
         (if error (vikix-office--failure error)
           (condition-case err
               (let* ((data (json-parse-string output :object-type 'alist :array-type 'list
                                               :null-object nil :false-object :false))
                      (errors (alist-get 'errors data)))
                 (let ((version (alist-get 'version data)))
                   (unless (and (memq version vikix-office-snapshot-versions) (assq 'desks data))
                     (if (and (numberp version) (assq 'desks data))
                         (error "Office snapshot version %d: this page reads %s (vikix update brought a newer backend: M-x load-file ~/.local/share/vikix/emacs/vikix-office.el, or restart Emacs)"
                                version (mapconcat #'number-to-string vikix-office-snapshot-versions " and "))
                       (error "Invalid Office snapshot"))))
                 ;; A partial observation must not erase useful previous agents
                 ;; or turn them into 'stopped'. Keep the view, labelled stale.
                 (if (and errors vikix-office--data)
                     (vikix-office--failure (string-join errors "; "))
                   (setq vikix-office--data data)
                   (vikix-office--render)
                   (vikix-office--status
                    (if errors (string-join errors "; ")
                      (concat "Updated " (vikix-office--time (alist-get 'at data))
                              " · g refresh · RET page · 1..5 section · s sort · h history · T new task · N new desk · w worker · a go to agent · y accept · b send back · D answer · q close Office")))))
             (error (vikix-office--failure (error-message-string err))))))))))

(defun vikix-office--positive (value) (and (numberp value) (> value 0)))
(defun vikix-office--worker-p (r)
  "A desk that stands, where the worker's actions make sense."
  (and r (not (vikix-office--folder-p r)) (eq (alist-get 'exists r) t) (not (eq (alist-get 'archived r) t))))

(defun vikix-office--worker-line (w)
  "One worker of a desk's history in a line: how it ended, who, its task."
  (concat (let ((status (alist-get 'status w)) (left (alist-get 'left w)))
            (cond ((not (member status '(nil ""))) (vikix-office--one-line status))
                  ((not (member left '(nil ""))) (vikix-office--one-line left))
                  (t "no status")))
          (let ((provider (alist-get 'provider w)))
            (if (member provider '(nil "")) "" (concat " · " (vikix-office--one-line provider))))
          " · " (vikix-office--one-line (or (alist-get 'task w) ""))))

(defun vikix-office--launch-words (r)
  "The desk's task as its record numbers it: \"#104 · \" for a launch with
a number, \"launch order unknown · \" for a task record from before, and
nothing for a desk with no task record (vikix agents tasks)."
  (let ((task (alist-get 'task_record r)) (seq (alist-get 'launch_seq r)))
    (cond ((numberp seq) (format "#%d · " seq))
          ((and task (alist-get 'id task)) "launch order unknown · ")
          (t ""))))

(defun vikix-office--worker-words (state)
  "The worker's state as observed, with how sure: \"idle (reliable: the
title's mark)\"; nothing for none."
  (if (and state (alist-get 'state state))
      (format "%s (%s: %s)" (vikix-office--one-line (alist-get 'state state))
              (vikix-office--one-line (alist-get 'sure state)) (vikix-office--one-line (alist-get 'source state)))
    ""))

(defun vikix-office--event-line (e)
  "One event of a task's history in a line: when, what, with its number, by
whom, and the words of its data that say something."
  (let* ((data (alist-get 'data e))
         (words (delq nil (mapcar (lambda (key)
                                    (let ((v (alist-get key data)))
                                      (cond ((member v '(nil "" :false)) nil)
                                            ((and (eq key 'from) (alist-get 'to data))
                                             (format "%s -> %s" v (alist-get 'to data)))
                                            ((eq key 'to) nil)
                                            ((eq key 'unknown) (concat "unknown: " (mapconcat #'vikix-office--one-line v "; ")))
                                            (t (format "%s %s" key (vikix-office--one-line v))))))
                                  '(status provider how from to on reason code version name unknown)))))
    (concat (vikix-office--time (alist-get 'at e)) " · " (vikix-office--one-line (alist-get 'kind e))
            (if (numberp (alist-get 'seq e)) (format " #%d" (alist-get 'seq e)) "")
            " · " (vikix-office--one-line (or (alist-get 'by e) "?"))
            (if words (concat " · " (string-join words ", ")) ""))))

(defun vikix-office--tester-line (tester)
  "The tester at work in a line: what runs, since when, waiting for a release."
  (let ((name (alist-get 'name tester)) (at (alist-get 'at tester)) (waiting (alist-get 'waiting tester)))
    (concat (mapconcat (lambda (run) (alist-get 'summary run)) (alist-get 'progress tester) " · ")
            (if (alist-get 'progress tester) " · " "")
            (if (member name '(nil "")) "running" (vikix-office--one-line name))
            (if (vikix-office--positive at) (concat " · since " (vikix-office--clock at)) "")
            (if (member waiting '(nil "")) "" (concat " · waiting for the release of " (vikix-office--one-line waiting))))))

(defconst vikix-office--release-step-names '("checking" "origin" "onto main" "testing" "merging" "version" "desk")
  "The seven steps of a release, short, in the script's order.
RELEASE_STEPS in lib/office.py has them in full.")

(defun vikix-office--release-line (release)
  "RELEASE in a line, as lib/office.py says it: its step of how many, what
it does, since when, whom it is behind, how long is left. A snapshot from
before has no line: then the step's words, since when, and its kind."
  (let ((line (alist-get 'line release)))
    (if (not (member line '(nil "")))
        (vikix-office--one-line line)
      (concat (vikix-office--one-line (alist-get 'state release))
              " · since " (vikix-office--clock (alist-get 'since release))
              (let ((kind (alist-get 'kind release)))
                (if (member kind '(nil "")) "" (concat " · " (vikix-office--one-line kind))))))))

(defun vikix-office--releases-ended ()
  "The releases that ended in the day before the snapshot, the latest
first, as lib/office.py's release_ended gives them (it keeps two days of
them, for what needs you). Nil from a backend that has none."
  (let ((at (alist-get 'at vikix-office--data)))
    (seq-filter (lambda (r)
                  (let ((ended (alist-get 'at r)))
                    (and (numberp ended) (numberp at) (<= (- at ended) 86400))))
                (alist-get 'releases_ended vikix-office--data))))

(defun vikix-office--release-steps (release width)
  "The steps of RELEASE as a strip, the one under way in bold, the ones
done in the shade, the ones to come plain; nil while it waits for its
turn, for a note without a step, or when the strip is wider than WIDTH."
  (let ((step (alist-get 'step release)) (i 0) (parts nil))
    (when (and (numberp step) (> step 0))
      (dolist (name vikix-office--release-step-names)
        (setq i (1+ i))
        (push (cond ((< i step) (propertize name 'face 'shadow))
                    ((= i step) (propertize name 'face 'bold))
                    (t name))
              parts))
      (let ((strip (mapconcat #'identity (nreverse parts) (propertize " › " 'face 'shadow))))
        (and (<= (string-width strip) width) strip)))))

(defun vikix-office--seconds (value)
  "VALUE seconds in words: 40 s, 6 min 40 s, 1 h 5 min; \"\" for none."
  (if (not (numberp value)) ""
    (let* ((n (max 0 (round value))) (h (/ n 3600)) (m (/ (% n 3600) 60)) (sec (% n 60)))
      (cond ((> h 0) (if (> m 0) (format "%d h %d min" h m) (format "%d h" h)))
            ((> m 0) (if (> sec 0) (format "%d min %d s" m sec) (format "%d min" m)))
            (t (format "%d s" sec))))))
(defun vikix-office--test-cells (test)
  "A test of a run (`test_progress' in lib/agents/tester.py) as the cells
of its row: name, state, how long, the estimate, and a note (stalled)."
  (let ((state (vikix-office--text (alist-get 'state test)))
        (elapsed (alist-get 'elapsed test)) (expected (alist-get 'expected test))
        (left (alist-get 'remaining test)))
    (list (vikix-office--one-line (alist-get 'name test))
          state
          (if (equal state "queued") "" (vikix-office--seconds elapsed))
          (cond ((member state '("passed" "failed")) "")
                ((not (numberp expected)) "unknown")
                ((equal state "queued") (concat "about " (vikix-office--seconds expected)))
                ((vikix-office--positive left) (concat "about " (vikix-office--seconds left) " left"))
                (t "past estimate"))
          (if (eq (alist-get 'stalled test) t) "suspected stalled" ""))))
(defun vikix-office--test-face (test)
  "The face of a test's row: a suspected stall warns, an ended test is in the shade."
  (cond ((eq (alist-get 'stalled test) t) 'warning)
        ((equal (alist-get 'state test) "failed") 'error)
        ((member (alist-get 'state test) '("passed" "queued")) 'shadow)))

(defun vikix-office--table (width chars head rows &optional faces)
  "A table inside a box: HEAD, the columns' names in the shade, then ROWS,
each a list of strings, in FACES (one per row, or nil). Each column is as
wide as its widest cell, two spaces apart; the last takes what is left
of WIDTH and is cut to it, so the box's side stays where it is."
  (let* ((cells (cons head rows))
         (count (apply #'max (mapcar #'length cells)))
         (widths (mapcar (lambda (i) (apply #'max 1 (mapcar (lambda (r) (string-width (or (nth i r) ""))) cells)))
                         (number-sequence 0 (1- count))))
         (first-width (apply #'+ (* 2 (1- count)) (butlast widths))))
    (cl-labels ((line (row face)
                  (let ((text "") (i 0))
                    (dolist (w widths)
                      (let ((cell (or (nth i row) "")))
                        (setq text (concat text
                                           (if (= i (1- count))
                                               (truncate-string-to-width cell (max 1 (- width first-width)) nil nil "…")
                                             (concat (truncate-string-to-width cell w nil ?\s) "  "))))
                        (setq i (1+ i))))
                    (vikix-office--line width chars (if face (propertize text 'face face) text)))))
      (line head 'shadow)
      (let ((rest faces))
        (dolist (row rows)
          (line row (car rest))
          (setq rest (cdr rest)))))))

(defun vikix-office--button (label action)
  (insert-text-button label 'follow-link t 'action (lambda (_) (funcall action)))
  (insert "  "))

;; The boxes. Each group of desks, and each section of a desk's details, is
;; drawn in one, a labelled row a line, so the two panes read as tables
;; and not as prose (2026-10-08: as prose the Office was a wall of text).
;; The width is the buffer's window's, measured at each drawing and again
;; when the window is resized; a terminal that can't show the box
;; characters gets ASCII ones.
(defvar-local vikix-office--width nil "The inner width the buffer was last drawn at.")
(defun vikix-office--geometry (&optional window)
  "The inner width to draw at and the box's characters, for this buffer's
WINDOW, or the window given (a form drawn before it is placed)."
  (let ((window (or window (get-buffer-window (current-buffer) t))))
    (cons (max 40 (- (if window (window-body-width window) 80) 5))
          (if (with-selected-window (or window (selected-window)) (char-displayable-p ?│))
              "┌┐└┘─│├┤" "++++-|++"))))
(defun vikix-office--fill (text width)
  "TEXT as lines of at most WIDTH columns, broken at spaces."
  (let ((lines nil) (line ""))
    (dolist (word (split-string (vikix-office--one-line text) " +" t))
      ;; A word wider than a line (a path) is cut.
      (while (> (string-width word) width)
        (let ((head (truncate-string-to-width word width)))
          (when (string-empty-p head) (setq head (substring word 0 1)))
          (unless (string-empty-p line) (push line lines) (setq line ""))
          (push head lines)
          (setq word (substring word (length head)))))
      (cond ((string-empty-p line) (setq line word))
            ((<= (+ (string-width line) 1 (string-width word)) width)
             (setq line (concat line " " word)))
            (t (push line lines) (setq line word))))
    (nreverse (cons line lines))))
(defun vikix-office--edge (chars left right width title)
  "A box's horizontal edge, WIDTH wide inside, with TITLE in it when given.
LEFT and RIGHT index the corners, or the joins of a rule, in CHARS."
  (let* ((bar (aref chars 4))
         (label (if (member title '(nil "")) ""
                  (concat " " (truncate-string-to-width title (- width 2) nil nil "…") " "))))
    (insert (propertize (string (aref chars left) bar) 'face 'shadow)
            (propertize label 'face 'bold)
            (propertize (concat (make-string (- (1+ width) (string-width label)) bar)
                                (string (aref chars right)))
                        'face 'shadow)
            "\n")))
(defun vikix-office--box-top (width chars title) (vikix-office--edge chars 0 1 width title))
(defun vikix-office--box-bottom (width chars) (vikix-office--edge chars 2 3 width nil) (insert "\n"))
(defun vikix-office--box-rule (width chars) (vikix-office--edge chars 6 7 width nil))
(defvar vikix-office--side nil
  "While a live box is drawn: where its lines' left side begins, and the side.")
(defvar-local vikix-office--live nil
  "The live boxes' inner width and side, for `vikix-office--live-sides'.")
(defun vikix-office--side-close ()
  "The left side over the live box's lines since it began: an overlay whose
`line-prefix' is the side, so a field that grows (the form's) keeps it."
  (let ((o (make-overlay (car vikix-office--side) (point))))
    (overlay-put o 'line-prefix (cdr vikix-office--side))
    (overlay-put o 'wrap-prefix (cdr vikix-office--side))
    (overlay-put o 'vikix-office-side t)))
(defun vikix-office--live-box (width chars title body)
  "A box whose lines are typed in (the New plan form's tasks): its top edge
with TITLE, BODY, a function that inserts its lines, and the bottom edge.
Every line of BODY gets the left side (`vikix-office--side-close'), and the
right side comes from `vikix-office--live-sides', put again after each
change, since a field's lines come and go as you type. BODY draws a rule
between its parts with `vikix-office--live-rule'."
  (vikix-office--box-top width chars title)
  (let ((vikix-office--side (cons (point) (propertize (string (aref chars 5)) 'face 'shadow))))
    (funcall body)
    (vikix-office--side-close))
  (vikix-office--edge chars 2 3 width nil))
(defun vikix-office--live-rule (width chars)
  "A rule across a live box, between two of its parts: the side ends above
it and begins again below."
  (vikix-office--side-close)
  (vikix-office--box-rule width chars)
  (setcar vikix-office--side (point)))
(defun vikix-office--live-sides (&rest _)
  "The right side of every line of this buffer's live boxes, put again: an
overlay on each line's end whose before-string reaches the box's edge (a
stretch aligned to its column: the fields' and buttons' faces have a box
of some pixels, so spaces would land beside it) and ends in the side; a
line inside a field reaches it in the field's face, so the field is grey
to the edge and no further. On `after-change-functions' once the form is
drawn, and after each command (the arguments are the hook's)."
  (when vikix-office--live
    (remove-overlays (point-min) (point-max) 'vikix-office-right t)
    (let ((width (car vikix-office--live)) (side (cdr vikix-office--live)))
      (dolist (o (overlays-in (point-min) (point-max)))
        (when (overlay-get o 'vikix-office-side)
          (save-excursion
            (goto-char (overlay-start o))
            (while (search-forward "\n" (overlay-end o) t)
              (let* ((at (1- (point)))
                     (field (cl-some (lambda (f)
                                       ;; A text field ends in a newline of its own, which widget
                                       ;; marks with a boundary overlay: its invisible after-string
                                       ;; makes the next line's stretch zero wide, and its face
                                       ;; paints a column past the side; neither is needed here.
                                       (when (eq (overlay-get f 'field) 'boundary)
                                         (overlay-put f 'after-string nil)
                                         (overlay-put f 'face nil))
                                       (overlay-get f 'field))
                                     (overlays-at at)))
                     ;; The left side is a column of the line that current-column doesn't count.
                     (full (>= (1+ (save-excursion (goto-char at) (current-column))) (+ width 3)))
                     (r (make-overlay at (point) nil t nil)))
                (overlay-put r 'vikix-office-right t)
                (overlay-put r 'before-string
                             ;; cursor: at the line's end point stands before the string,
                             ;; and the cursor is drawn on its first character, not after it.
                             (concat (propertize " " 'display `(space :align-to ,(+ width 3))
                                                 'cursor (not full) 'face (and field 'widget-field))
                                     (propertize side 'cursor full)))))))))))
(defun vikix-office--line (width chars content)
  "One line of a box: CONTENT, a string or a function that inserts it, padded."
  (let ((side (propertize (string (aref chars 5)) 'face 'shadow)))
    (insert side " ")
    (if (functionp content) (funcall content) (insert content))
    (let ((used (- (current-column) 2)))
      (when (< used width) (insert (make-string (- width used) ?\s))))
    (insert " " side "\n")))
(defun vikix-office--field-lines (width chars label-width label lines &optional face)
  "A box's row: LABEL in a column LABEL-WIDTH wide, LINES beside it, in FACE
unless a line carries faces of its own."
  (let ((first t))
    (dolist (line lines)
      (vikix-office--line width chars
                          (concat (truncate-string-to-width (if first (or label "") "") label-width nil ?\s)
                                  (if face (propertize line 'face face) line)))
      (setq first nil))))
(defun vikix-office--field (width chars label-width label text &optional face)
  "A box's row: LABEL in a column LABEL-WIDTH wide, TEXT filled beside it, in FACE."
  (vikix-office--field-lines width chars label-width label (vikix-office--fill text (- width label-width)) face))
(defun vikix-office--signed-lines (width label-width text by at)
  "TEXT filled beside a label LABEL-WIDTH wide, with who wrote it (BY) and
when (AT) in the shade at its end: on its last line when it fits there,
else on a line of its own. One row, however many hands the box has."
  (let* ((room (- width label-width))
         (lines (vikix-office--fill text room))
         (last (car (last lines)))
         (sig (concat (vikix-office--text by) " · " (vikix-office--time at))))
    (if (<= (+ (string-width last) 3 (string-width sig)) room)
        (append (butlast lines) (list (concat last (propertize (concat " · " sig) 'face 'shadow))))
      (append lines (list (propertize sig 'face 'shadow))))))
(defun vikix-office--bullet (label-width)
  "A list item's label: a bullet at the label column's end, so the item's
lines hang together under its first."
  (concat (make-string (max 0 (- label-width 2)) ?\s) "•"))
(defun vikix-office--signed-field (width chars label-width label text by at)
  "A box's row of TEXT, signed BY at AT (`vikix-office--signed-lines')."
  (vikix-office--field-lines width chars label-width label (vikix-office--signed-lines width label-width text by at)))
(defun vikix-office--note (width chars text)
  "A line of a box that says something about the box, in the shade."
  (vikix-office--field width chars 0 "" text 'shadow))
(defun vikix-office--agent-workspace (agent)
  "The live AGENT's workspace, without guessing for a windowless session."
  (let ((workspace (alist-get 'workspace agent)))
    (cond ((not (member workspace '(nil "")))
           (concat "workspace " (vikix-office--one-line workspace)))
          ((member (alist-get 'window agent) '(nil "")) "no desktop window")
          (t "workspace unknown"))))
(defun vikix-office--label-width (labels least)
  "A label column wide enough for LABELS, two spaces of air, and at least LEAST."
  (apply #'max least (mapcar (lambda (l) (+ 2 (string-width l))) labels)))
(defun vikix-office--resized (window)
  "Draw the buffer again when its WINDOW's width is not the one it was drawn at."
  (when (window-live-p window)
    (let ((owner (vikix-office--owner-buffer)))
      (when (and (buffer-live-p owner)
                 (not (buffer-local-value 'vikix-office--closed owner))
                 (not (equal vikix-office--width (car (vikix-office--geometry)))))
        (if (eq owner (current-buffer)) (vikix-office--render)
          (with-current-buffer owner (vikix-office--render-detail)))))))

(defun vikix-office--plans-box (width chars owner plans title)
  "The box TITLE of PLANS (the snapshot's plans or plans_done), a plan a
group of rows: its name, project and state (a done plan says when), then
a line a desk saying where that desk's chain stands, and what needs you
in the asks face. A plan not run yet (plan new, the New plan form;
~/.config/vikix/plans) is a draft among them, with its Run once its
EDIT: lines are written. Each plan ends with the acts its state takes:
Run, Pause, Stop, Edit, Log; a done plan has Edit and Log alone. Nothing
is drawn when PLANS is empty."
  (when plans
    (let ((label-width (vikix-office--label-width
                        (apply #'append (mapcar (lambda (p) (mapcar (lambda (d) (vikix-office--one-line (alist-get 'topic d)))
                                                                     (alist-get 'desks p)))
                                                plans))
                        8))
          (first t))
      (vikix-office--box-top width chars title)
      (dolist (p plans)
        (unless first (vikix-office--box-rule width chars))
        (setq first nil)
        (vikix-office--line width chars
                            (lambda ()
                              (insert (propertize (vikix-office--one-line (alist-get 'name p)) 'face 'bold)
                                      " · " (vikix-office--one-line (alist-get 'project p))
                                      " · " (vikix-office--one-line (alist-get 'state p))
                                      (let ((done (alist-get 'done p)))
                                        (if (and (equal (alist-get 'state p) "done") (numberp done) (> done 0))
                                            (concat " " (vikix-office--time done)) ""))
                                      (let ((n (alist-get 'at_once p)))
                                        (if (and n (not (eq n :null))) (format " · %s at once" n) ""))
                                      (if (equal (alist-get 'gate p) "me") " · your yes before a release" ""))))
        (let ((err (alist-get 'error p)))
          (if (not (member err '(nil "")))
              (vikix-office--field width chars label-width "" (vikix-office--one-line err) 'vikix-office-asks)
            (dolist (d (alist-get 'desks p))
              (vikix-office--field width chars label-width (vikix-office--one-line (alist-get 'topic d))
                                   (let ((line (vikix-office--one-line (alist-get 'line d))))
                                     (if (equal line "") "nothing yet" line))
                                   (and (eq (alist-get 'released d) t) 'shadow)))
            (dolist (n (alist-get 'needs p))
              (vikix-office--field width chars label-width "Needs you" (vikix-office--one-line n) 'vikix-office-asks))))
        (let ((file (alist-get 'file p)) (state (alist-get 'state p)) (err (alist-get 'error p))
              (edit (alist-get 'edit p)))
          (vikix-office--line
           width chars
           (lambda ()
             (when (and (member err '(nil "")) (null edit) (member state '("draft" "stopped" "not running")))
               (vikix-office--button (if (equal state "draft") "Run" "Run again")
                                     (lambda () (with-current-buffer owner (vikix-office-plan-act "run" file)))))
             (when (equal state "paused")
               (vikix-office--button "Go on" (lambda () (with-current-buffer owner (vikix-office-plan-act "run" file)))))
             (when (equal state "running")
               (vikix-office--button "Pause" (lambda () (with-current-buffer owner (vikix-office-plan-act "pause" file)))))
             (when (member state '("running" "paused"))
               (vikix-office--button "Stop" (lambda () (with-current-buffer owner (vikix-office-plan-act "stop" file)))))
             (vikix-office--button "Edit" (lambda () (with-current-buffer owner (vikix-office-show-file file))))
             (when (member state '("running" "paused" "stopped" "done"))
               (vikix-office--button "Log" (lambda () (with-current-buffer owner (vikix-office-plan-log file)))))))))
      (vikix-office--box-bottom width chars))))


(defun vikix-office-answer (&optional decision)
  "Answer a registered question, choosing explicitly or writing other words."
  (interactive)
  (setq decision (or decision (alist-get 'question (get-text-property (point) 'vikix-office-attention))))
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((questions (cl-remove-if (lambda (d) (alist-get 'answer d))
                                   (alist-get 'questions (alist-get 'task_record (vikix-office--row)))))
           (d (or decision
                  (let* ((options (mapcar (lambda (q) (cons (concat (alist-get 'id q) ": " (alist-get 'question q)) q)) questions)))
                    (unless options (user-error "No open decision at this desk"))
                    (cdr (assoc (completing-read "Decision: " options nil t) options)))))
           (choices (mapcar (lambda (c) (cons (concat (alist-get 'label c) ": " (alist-get 'consequence c))
                                              (alist-get 'label c))) (alist-get 'choices d)))
           (choice (if choices
                       (completing-read (concat (alist-get 'question d) " ") (append (mapcar #'car choices) '("Other…")) nil t)
                     "Other…"))
           (text (if (equal choice "Other…") (read-string "Your answer: ") (cdr (assoc choice choices)))))
      (when (and (stringp text) (not (string-empty-p (string-trim text))))
        (vikix-office--act (list "office" "--answer" (alist-get 'id d) text) #'vikix-office-refresh)))))

(defun vikix-office--attention-box (width chars owner)
  "Actionable items above the desks, with their actual waiting time."
  (let ((items (alist-get 'attention vikix-office--data)))
    (let ((start (point)))
      (vikix-office--box-top width chars (vikix-office--section-title "Needs attention" items))
      (put-text-property start (point) 'vikix-office-section "Needs attention"))
    (if (null items) (vikix-office--note width chars "nothing waiting")
      (dolist (item items)
        (let ((d (alist-get 'question item)) (pid (alist-get 'pid item))
              (desk (alist-get 'desk item)) (start (point)))
          (vikix-office--note width chars
                              (concat (alist-get 'kind item) " · " (alist-get 'title item)
                                      " · " (if (numberp (alist-get 'since item))
                                                (concat (vikix-office--seconds (- (float-time) (alist-get 'since item))) " waiting")
                                              "waiting time unknown")))
          (vikix-office--note width chars
                              (concat (vikix-office--text (alist-get 'project item)) " · "
                                      (if (member (alist-get 'worker item) '(nil ""))
                                          (concat (vikix-office--text (alist-get 'provider item)) " · no worker observed")
                                        (alist-get 'worker item))
                                      " · " (if (numberp (alist-get 'seq item)) (format "#%d" (alist-get 'seq item)) "launch order unknown")
                                      " · " (vikix-office--text (alist-get 'task item))))
          (vikix-office--note width chars (alist-get 'why item))
          (when d
            (unless (member (alist-get 'context d) '(nil ""))
              (vikix-office--note width chars (concat "Context: " (alist-get 'context d))))
            (dolist (c (alist-get 'choices d))
              (vikix-office--note width chars (concat (alist-get 'label c) ": " (alist-get 'consequence c))))
            (unless (member (alist-get 'recommended d) '(nil ""))
              (vikix-office--note width chars (concat "Recommended: " (alist-get 'recommended d) " — " (alist-get 'reason d)))))
          (vikix-office--line width chars
           (lambda ()
             (when d
               (vikix-office--button "Answer…" (lambda () (with-current-buffer owner (vikix-office-answer d)))))
             (when pid
               (vikix-office--button "Go to agent" (lambda () (with-current-buffer owner
                                                              (vikix-office--act (list "office" "--go" (number-to-string pid)))))))
             (when (member "test" (alist-get 'actions item))
               (vikix-office--button "Test again" (lambda () (with-current-buffer owner
                                                            (vikix-office--act (list "office" "--test" desk) #'vikix-office-refresh)))))
             (when (member "done" (alist-get 'actions item))
               ;; Nothing to release at this desk (no repository, or a
               ;; branch merged by hand): the task is done on your word.
               (vikix-office--button "Done"
                                    (lambda () (with-current-buffer owner
                                                 (vikix-office--act (list "office" "--done" desk) #'vikix-office-refresh)))))
             (when (member "release" (alist-get 'actions item))
               (vikix-office--button "Release…"
                                    (lambda () (with-current-buffer owner
                                                 (let ((summary (read-string "Release summary: ")))
                                                   (unless (string-empty-p (string-trim summary))
                                                     (vikix-office--act (list "office" "--release" desk summary) #'vikix-office-refresh)))))))
             (when (member "accept" (alist-get 'actions item))
               (vikix-office--button "Accept review"
                                    (lambda () (with-current-buffer owner
                                                 (vikix-office--act (list "office" "--accept" desk) #'vikix-office-refresh))))
               (vikix-office--button "Back to work…"
                                    (lambda () (with-current-buffer owner
                                                 (vikix-office--act (list "office" "--back" desk (read-string "What needs changing? "))
                                                                     #'vikix-office-refresh)))))
             (when (member "register" (alist-get 'actions item))
               (vikix-office--button "Register decision…"
                                    (lambda () (with-current-buffer owner
                                                 (vikix-office--act
                                                  (list "ask" (read-string "Question: " (alist-get 'why item)) "--desk" desk "--blocks")
                                                  #'vikix-office-refresh)))))
             (when (and desk (not (string-empty-p desk)))
               (vikix-office--button "Desk" (lambda () (with-current-buffer owner
                                                       (setq vikix-office--selected desk)
                                                       (vikix-office--render-detail)
                                                       (vikix-office-details)))))))
          (add-text-properties start (point) (list 'vikix-office-attention item)))))
    (vikix-office--box-bottom width chars)))

(defun vikix-office-queue-action (action &optional task)
  "Apply ACTION to the queue task at point, or the selected desk's task."
  (let ((at-point (get-text-property (point) 'vikix-office-queue-task)))
    (with-current-buffer (vikix-office--owner-buffer)
      (let* ((id (or task at-point (alist-get 'id (alist-get 'task_record (vikix-office--row)))))
             (record (cl-find id (alist-get 'tasks vikix-office--data)
                              :key (lambda (r) (alist-get 'id r)) :test #'equal))
             (args
              (cond
               ((equal action "start") (append '("queue" "start") (when id (list id))))
               ((member action '("pause" "go")) (list "queue" action))
               ((not id) (user-error "Select a task first"))
               ((member action '("priority-up" "priority-down"))
                (let* ((priorities '("critical" "high" "normal" "low"))
                       (index (or (cl-position (alist-get 'priority record) priorities :test #'equal) 2))
                       (new (max 0 (min 3 (+ index (if (equal action "priority-up") -1 1))))))
                  (list "task" "priority" id (nth new priorities))))
               ((equal action "cancel")
                (unless (yes-or-no-p "Cancel this task? Its worker, if any, keeps running. ")
                  (user-error "Cancelled"))
                (list "task" "cancel" id (read-string "Reason: ")))
               ((equal action "ready") (list "task" "ready" id))
               (t (list "queue" action id)))))
        (vikix-office--act args #'vikix-office-refresh)))))

(defun vikix-office--frame-title ()
  "The Office's own frame named with the count of what needs attention: The Office (3)."
  (when (and vikix-office--own-frame (frame-live-p vikix-office--frame)
             (eq (frame-parameter vikix-office--frame 'vikix-office-buffer) (current-buffer)))
    (let ((n (length (alist-get 'attention vikix-office--data))))
      (set-frame-parameter vikix-office--frame 'name (if (> n 0) (format "The Office (%d)" n) "The Office")))))
(defun vikix-office--count-words (name rows)
  "What the section NAME holds, in words: the Queue's queued tasks, ready
ones and proposals apart, so a count never says queued of a task that
isn't."
  (let ((n (length rows)))
    (pcase name
      ("Needs attention" (cond ((= n 0) "nothing waiting") ((= n 1) "1 thing to do") (t (format "%d things to do" n))))
      ("Queue" (let* ((queued (seq-count (lambda (r) (equal (alist-get 'status r) "queued")) rows))
                      (proposed (seq-count (lambda (r) (equal (alist-get 'status r) "backlog")) rows))
                      (ready (- n queued proposed)))
                 (if (= n 0) "empty"
                   (string-join (delq nil (list (if (> queued 0) (format "%d queued" queued) "none queued")
                                                (and (> ready 0) (format "%d ready to queue" ready))
                                                (and (> proposed 0) (format "%d waiting for your approval" proposed))))
                                ", "))))
      ("Completed" (if (= n 0) "none today" (format "%d today" n)))
      (_ (cond ((= n 0) "none") ((= n 1) "1 task") (t (format "%d tasks" n)))))))
(defun vikix-office--section-title (name rows)
  "The box title of the section NAME holding ROWS: its name, what it holds
in words (`vikix-office--count-words'), the sort for Running and
Completed, and the key that goes to it (press 3). The two sections of
the desks' page have no key and count plainly."
  (let ((n (cdr (assoc name vikix-office--section-numbers))))
    (concat (pcase name ("Desks" "Desks standing empty") ("Closed" "Closed today") (_ name))
            (if n (concat ": " (vikix-office--count-words name rows)) (format " (%d)" (length rows)))
            (if (and (member name '("Running" "Completed")) rows)
                (concat " · " (or (cdr (assoc vikix-office--sort vikix-office--sort-words)) vikix-office--sort)) "")
            (if n (format " · press %d" n) ""))))
(defun vikix-office--queue-words (queue)
  "The scheduler's summary in words: the workers running and at_once,
whether it starts the next by itself (auto), and whether you paused it."
  (format "%s workers running, up to %s at once · %s%s"
          (alist-get 'active queue) (alist-get 'at_once queue)
          (if (eq (alist-get 'auto queue) t) "auto on: the next starts when a slot is free"
            "auto off: nothing starts by itself, Start next does")
          (if (eq (alist-get 'paused queue) t) " · scheduler paused by you" "")))
(defun vikix-office--section-box (width chars owner name label-width)
  "The section NAME as a box: its rows (`vikix-office--board-row-draw'), a
rule between them; the Queue's with the scheduler's summary and its acts
first; an empty one says so."
  (let* ((rows (vikix-office--section-rows name)) (first t) (start (point))
         (queue (alist-get 'queue vikix-office--data)))
    (vikix-office--box-top width chars (vikix-office--section-title name rows))
    (put-text-property start (point) 'vikix-office-section name)
    (when (and (equal name "Queue") queue)
      (vikix-office--note width chars (vikix-office--queue-words queue))
      (let ((next (alist-get 'next queue)))
        (vikix-office--note width chars
                            (if next (concat "Next to start: " (alist-get 'title next) " — " (alist-get 'why next))
                              "Next to start: none can start now")))
      (vikix-office--line width chars
       (lambda ()
         (vikix-office--button "Start next" (lambda () (with-current-buffer owner
                                                         (vikix-office--act '("queue" "start") #'vikix-office-refresh))))
         (let ((action (if (eq (alist-get 'paused queue) t) "go" "pause")))
           (vikix-office--button (if (equal action "go") "Resume queue" "Pause queue")
                                (lambda () (with-current-buffer owner (vikix-office-queue-action action))))))))
    (if (null rows)
        (vikix-office--note width chars (pcase name ("Running" "nothing runs") ("Queue" "nothing queued")
                                               ("Blocked" "nothing blocked") ("Completed" "nothing completed today")
                                               (_ "none")))
      (dolist (row rows)
        (unless first (vikix-office--box-rule width chars))
        (setq first nil)
        (vikix-office--board-row-draw width chars owner name row label-width)))
    (vikix-office--box-bottom width chars)))
(defun vikix-office--board-row-draw (width chars owner name row label-width)
  "One row of the board in the section NAME: its line as a button that
selects it (the task's: number, provider, place, how long, its state in a
word, its words; a desk's: the place), its second line when the board
has one, the desk's fields under it when the row is at a desk, and the
acts the section takes on a task (the queue's, Make ready, Queue it)."
  (let* ((id (alist-get 'id row)) (task (alist-get 'task row)) (task (and (stringp task) (not (equal task "")) task))
         (desk (vikix-office--desk (alist-get 'desk row)))
         (line (alist-get 'line row)) (detail (alist-get 'detail row)) (status (alist-get 'status row))
         (start (point))
         ;; The desk's colour: what its terminal needs of you, as the desktop shows it.
         (face (and desk (vikix-office--attention-face (alist-get 'attention desk)))))
    (vikix-office--line
     width chars
     (lambda ()
       (insert-text-button (truncate-string-to-width (vikix-office--one-line (or line (and desk (alist-get 'title desk)) (alist-get 'title row) id))
                                                     width nil nil "…")
                           'face (if face (list face 'button) 'button)
                           'follow-link t 'action
                           (lambda (button)
                             (goto-char (button-start button))
                             (setq vikix-office--selected id)
                             (vikix-office--render-detail)
                             (vikix-office-details)))))
    (unless (member detail '(nil "")) (vikix-office--note width chars (vikix-office--one-line detail)))
    (when desk (vikix-office--desk-fields width chars owner desk label-width (and line t)))
    (when task
      (cond ((equal name "Queue")
             (vikix-office--line width chars
              (lambda ()
                (dolist (choice (if (equal status "queued")
                                    '(("Start" . "start") ("Run next" . "next") ("Up" . "up") ("Down" . "down")
                                      ("Priority +" . "priority-up") ("Priority −" . "priority-down") ("Defer" . "defer") ("Cancel" . "cancel"))
                                  (if (equal status "backlog") '(("Approve" . "ready") ("Cancel" . "cancel"))
                                    '(("Queue it" . "add") ("Priority +" . "priority-up") ("Priority −" . "priority-down") ("Cancel" . "cancel")))))
                  (let ((action (cdr choice)))
                    (vikix-office--button (car choice) (lambda () (with-current-buffer owner
                                                                     (vikix-office-queue-action action task)))))))))
            ((equal name "Blocked")
             (vikix-office--line width chars
              (lambda () (vikix-office--button "Make ready" (lambda () (with-current-buffer owner
                                                                          (vikix-office-queue-action "ready" task)))))))
            ((and (equal name "Desks") (equal status "ready"))
             (vikix-office--line width chars
              (lambda () (vikix-office--button "Queue it" (lambda () (with-current-buffer owner
                                                                        (vikix-office-queue-action "add" task)))))))))
    (add-text-properties start (point) (append (list 'office-id id) (and task (list 'vikix-office-queue-task task))))))
(defun vikix-office--desk-fields (width chars owner r label-width &optional headed)
  "The desk R's rows under its line: the project with its agents' workspaces
\(the launch number before it, unless the row's line is HEADED with it),
its Task, Live, Handoff, Release, Plan, Next and Before, its tests when
they run, and New worker… when it stands with nobody at it."
  (let ((id (alist-get 'id r)) (folder (vikix-office--folder-p r))
        (face (vikix-office--attention-face (alist-get 'attention r))))
    (vikix-office--note width chars
                        (concat (if headed "" (vikix-office--launch-words r))
                                (if folder "Not a desk"
                                  (vikix-office--one-line (or (alist-get 'project (alist-get 'desk r)) "Project unrecorded")))
                                " · "
                                (if (alist-get 'agents r)
                                    (mapconcat
                                     (lambda (a)
                                       (concat (vikix-office--one-line (alist-get 'agent a))
                                               " · " (vikix-office--agent-workspace a)))
                                     (alist-get 'agents r) "; ")
                                  (vikix-office--one-line (alist-get 'provider r)))))
    ;; The desk's task now, the user's words in a line; a desk with none
    ;; stands for a worker later. A plain folder has no record to hold one.
    (unless folder
      (let ((task (alist-get 'text (alist-get 'task r))))
        (vikix-office--field width chars label-width "Task"
                             (if (member task '(nil "")) "none yet: New worker… gives it one"
                               (truncate-string-to-width (vikix-office--one-line task)
                                                         (* 2 (- width label-width)) nil nil "…"))
                             (and (member task '(nil "")) 'shadow))))
    (vikix-office--field width chars label-width "Live"
                         (concat
                          (if (eq (alist-get 'live_known r) :false) "unknown"
                            (if (alist-get 'agents r)
                                (string-join (mapcar (lambda (a) (vikix-office--one-line (alist-get 'doing a))) (alist-get 'agents r)) ", ")
                              "none observed"))
                          ;; A worker's state: paused (by whom), its tests running, notes waiting for it.
                          (if (alist-get 'paused r) (concat " · paused by " (vikix-office--one-line (alist-get 'by (alist-get 'paused r)))) "")
                          (if (vikix-office--positive (alist-get 'testing r)) " · testing" "")
                          (let ((rv (alist-get 'reviewing r)))
                            (if (and rv (alist-get 'provider rv))
                                (concat " · under review by " (vikix-office--one-line (alist-get 'provider rv))) ""))
                          (if (vikix-office--positive (alist-get 'notes r))
                              (format " · %d note%s waiting" (alist-get 'notes r) (if (= (alist-get 'notes r) 1) "" "s")) ""))
                         face)
    ;; A plain folder keeps no handoff: nothing to say of one. Where
    ;; the work stands against the agent's estimate, while one stands.
    (unless folder
      (let ((estimate (alist-get 'estimate r)))
        (vikix-office--field width chars label-width "Handoff"
                             (concat (vikix-office--one-line (alist-get 'status r))
                                     (if (member estimate '(nil "")) "" (concat " · " (vikix-office--one-line estimate)))
                                     (if (eq (alist-get 'tests_off r) t) " · tests off" ""))))
      ;; .claude/release at work on this desk's branch.
      (let ((release (alist-get 'release r)))
        (unless (member release '(nil ""))
          (vikix-office--field width chars label-width "Release" (vikix-office--one-line release))))
      ;; The plan this desk is a part of (vikix agents plan), and where it has it.
      (let ((plan (alist-get 'plan r)))
        (unless (member plan '(nil ""))
          (vikix-office--field width chars label-width "Plan" (vikix-office--one-line plan)))))
    ;; Two lines of it at most here; the desk's details have it whole.
    (vikix-office--field width chars label-width "Next"
                         (truncate-string-to-width (vikix-office--one-line (alist-get 'next_action r))
                                                   (* 2 (- width label-width)) nil nil "…"))
    ;; The workers before this task, newest first, as the record's history
    ;; keeps them: how each ended, who, and its task; three here, all in the details.
    (let ((workers (alist-get 'workers r)))
      (when workers
        (vikix-office--field width chars label-width "Before"
                             (truncate-string-to-width
                              (concat (mapconcat #'vikix-office--worker-line (seq-take workers 3) "; ")
                                      (if (> (length workers) 3) (format "; %d more" (- (length workers) 3)) ""))
                              (* 2 (- width label-width)) nil nil "…")
                             'shadow)))
    ;; A desk whose tests run: what runs and since when, and Skip tests on
    ;; the row itself, so no desk has to be opened for it.
    (when (and (vikix-office--worker-p r) (vikix-office--positive (alist-get 'testing r)))
      (vikix-office--field width chars label-width "Tests" (vikix-office--tester-line (alist-get 'tester r)))
      (vikix-office--line width chars
                          (lambda ()
                            (unless (eq (alist-get 'direct (alist-get 'tester r)) t)
                              (vikix-office--button "Skip tests"
                                                    (lambda () (with-current-buffer owner
                                                                 (setq vikix-office--selected id)
                                                                 (vikix-office-skip-tests))))))))
    ;; A standing desk with nobody at it takes a new worker: the form, for
    ;; this row. With an agent there the button is not shown, as the
    ;; details show only the buttons that can act (Tell speaks to it).
    (when (and (vikix-office--worker-p r) (eq (alist-get 'live_known r) t) (not (alist-get 'agents r)))
      (vikix-office--line width chars
                          (lambda ()
                            (vikix-office--button "New worker…"
                                                  (lambda () (with-current-buffer owner
                                                               (setq vikix-office--selected id)
                                                               (vikix-office-worker)))))))))

;; The view across a redraw.  Every refresh erases the buffer and draws
;; it again, so a position in it means nothing after: a time written a
;; character longer above, a row come or gone, and the same number is
;; another line.  What a window shows, and where point is, are kept as
;; the line itself instead, an anchor (the row's id and how many lines
;; into the row; else the nearest text at or below and how far down it
;; is, a number in it allowed to change; the line's number as the last
;; resort), found again once the buffer is drawn.  And the window's start
;; is put back forced, so the lines being read stay where they were and
;; point follows them, never the view point: put back the other way, as
;; it was, the text moved at every refresh (2026-10-22).
(defun vikix-office--anchor (pos)
  "POS as what finds its line again after a redraw: a list of the row's id
at the line and how many lines into the row, the nearest text at or
below the line and how many lines down it is, the line's number and the column."
  (save-excursion
    (goto-char pos)
    (let* ((column (current-column)) (number (line-number-at-pos)) (bol (line-beginning-position))
           (id (or (get-text-property pos 'office-id) (get-text-property bol 'office-id)))
           (start (and id (vikix-office--position id)))
           (into (and start (count-lines start bol)))
           (down 0) text)
      (while (and (not text) (< down 8) (not (eobp)))
        (let ((line (buffer-substring-no-properties (line-beginning-position) (line-end-position))))
          (if (string-blank-p line)
              (progn (forward-line 1) (setq down (1+ down)))
            (setq text line))))
      (list (and start id) into text down number column))))
(defun vikix-office--line-found (text number)
  "The start of the line reading TEXT nearest line NUMBER, the very text
first, then with any number in it changed (a time); nil when there is none."
  (let (best)
    (dolist (re (list (concat "^" (regexp-quote text) "$")
                      (concat "^" (replace-regexp-in-string "[0-9]+" "[0-9]+" (regexp-quote text) t t) "$")))
      (unless best
        (save-excursion
          (goto-char (point-min))
          (while (re-search-forward re nil t)
            (let ((distance (abs (- (line-number-at-pos) number))))
              (when (or (null best) (< distance (car best)))
                (setq best (cons distance (line-beginning-position)))))))))
    (cdr best)))
(defun vikix-office--anchor-find (anchor)
  "Where ANCHOR's line is in the buffer as it is now, at its column."
  (pcase-let ((`(,id ,into ,text ,down ,number ,column) anchor))
    (save-excursion
      (goto-char
       (or (and id (let ((start (vikix-office--position id)))
                     (and start
                          (progn (goto-char start) (forward-line into)
                                 (and (equal (get-text-property (max start (point)) 'office-id) id) (point))))))
           (and text (let ((found (vikix-office--line-found text number)))
                       (and found (progn (goto-char found) (forward-line (- down)) (point)))))
           (progn (goto-char (point-min)) (forward-line (1- number)) (point))))
      (move-to-column column)
      (point))))
(defun vikix-office--views ()
  "Each window of the buffer with where it is: the window, its start's
anchor, its point's, its hscroll."
  (mapcar (lambda (w) (list w (vikix-office--anchor (window-start w)) (vikix-office--anchor (window-point w)) (window-hscroll w)))
          (get-buffer-window-list (current-buffer) nil t)))
(defun vikix-office--view-back (fresh here views)
  "After a redraw, put point and each window's view back where HERE's and
VIEWS' anchors are found, the start forced; on a FRESH page, at the top
with point where the caller put it."
  (if fresh
      (dolist (view views)
        (when (window-live-p (car view))
          (set-window-start (car view) (point-min) t)
          (set-window-hscroll (car view) 0)
          (set-window-point (car view) (point))))
    (goto-char (vikix-office--anchor-find here))
    (dolist (view views)
      (when (window-live-p (car view))
        (set-window-start (car view) (save-excursion (goto-char (vikix-office--anchor-find (nth 1 view)))
                                                     (line-beginning-position)))
        (set-window-hscroll (car view) (nth 3 view))
        (set-window-point (car view) (vikix-office--anchor-find (nth 2 view)))))))

(defun vikix-office--render ()
  (let* ((rows (vikix-office--rows))
         (owner (current-buffer))
         ;; A first draw or another page starts at the top; any other keeps the view.
         (fresh (or vikix-office--fresh (= (point-min) (point-max))))
         (here (vikix-office--anchor (point))) (views (vikix-office--views))
         (geometry (vikix-office--geometry)) (width (car geometry)) (chars (cdr geometry))
         (label-width 9))
    (setq vikix-office--fresh nil)
    (unless (vikix-office--board-row) (setq vikix-office--selected (alist-get 'id (car rows))))
    (setq vikix-office--width width)
    (vikix-office--attention-colours)
    (vikix-office--frame-title)
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (propertize "The Office\n" 'face '(:inherit variable-pitch :height 1.5 :weight bold)))
      (insert "A row a task: its number, its worker, where it stands; its desk under it. Conversations stay in their agent terminals.\n\n")
      (when (eq vikix-office--page 'desks)
        (vikix-office--button "New task…" (lambda () (with-current-buffer owner (vikix-office-new-task))))
        (vikix-office--button "New desk…" (lambda () (with-current-buffer owner (vikix-office-new-desk))))
        (vikix-office--button "New plan…" (lambda () (with-current-buffer owner (vikix-office-new-plan))))
        (vikix-office--button "New project…" (lambda () (with-current-buffer owner (vikix-office-new-project)))))
      (vikix-office--button "Guide" (lambda () (with-current-buffer owner (vikix-office-guide))))
      ;; The other pages' buttons, each with its count; on another page the
      ;; first is Back to desks.
      (unless (eq vikix-office--page 'desks)
        (vikix-office--button "Back to desks" (lambda () (with-current-buffer owner (vikix-office-show-page 'desks)))))
      (unless (eq vikix-office--page 'parked)
        (vikix-office--button (format "Desks and closed (%d)" (length (vikix-office--page-rows 'parked)))
                              (lambda () (with-current-buffer owner (vikix-office-show-page 'parked)))))
      (unless (eq vikix-office--page 'archive)
        (vikix-office--button (let ((n (length (alist-get 'plans_done vikix-office--data))))
                                (format "Archive (%d%s)" (length (alist-get 'archive vikix-office--data))
                                        (cond ((= n 0) "") ((= n 1) ", 1 plan") (t (format ", %d plans" n)))))
                              (lambda () (with-current-buffer owner (vikix-office-show-page 'archive)))))
      (when (and (eq vikix-office--page 'archive) rows (eq (alist-get 'live_known vikix-office--data) t)
                 (not (alist-get 'errors vikix-office--data)))
        (vikix-office--button "Purge archive…" (lambda () (with-current-buffer owner (vikix-office-purge-archive)))))
      (insert "\n\n")
      ;; The releases under way (.claude/release's queue, as --queue shows
      ;; it): a box when there are any, the one whose turn it is first; a
      ;; line when a repository has released before and none is under way;
      ;; nothing on a machine that never released. Under them, how the last
      ;; day's releases ended, the latest first (releases_ended): one that
      ;; wasn't released in the asking face, with why and the tests' log, so
      ;; a night's refusal is there in the morning. Both boxes are the first
      ;; page's alone.
      (when (eq vikix-office--page 'desks)
        (vikix-office--attention-box width chars owner)
        (let* ((releases (alist-get 'releases vikix-office--data))
               (ended (vikix-office--releases-ended)))
          (cond ((or releases ended)
                 (let ((label-width (vikix-office--label-width
                                     (mapcar (lambda (r) (vikix-office--one-line (alist-get 'topic r))) (append releases ended)) 8)))
                   (vikix-office--box-top width chars "Releases")
                   (when releases
                     (vikix-office--note width chars "The one whose turn it is first; the others wait for it. Seven steps each; how long is left comes from the tests' estimates."))
                   (dolist (r releases)
                     ;; Its step of the seven, what it does, since when, how long is left.
                     (vikix-office--field width chars label-width (vikix-office--one-line (alist-get 'topic r))
                                          (vikix-office--release-line r))
                     ;; The steps as a strip, the one under way marked.
                     (let ((strip (vikix-office--release-steps r (- width label-width))))
                       (when strip (vikix-office--field-lines width chars label-width "" (list strip))))
                     (vikix-office--field width chars label-width ""
                                          (concat (vikix-office--one-line (alist-get 'project r)) " · "
                                                  (vikix-office--one-line (alist-get 'summary r)))
                                          'shadow)
                     ;; Its tests while it tests: a row each, as the Testing box draws a run.
                     (let ((tests (alist-get 'tests r)))
                       (when tests
                         (vikix-office--table width chars '("Test" "State" "Time" "Estimate" "")
                                              (mapcar #'vikix-office--test-cells tests)
                                              (mapcar #'vikix-office--test-face tests)))))
                   (when ended
                     (vikix-office--note width chars (if releases "Ended in the last day, the latest first."
                                                       "None under way. Ended in the last day, the latest first."))
                     (dolist (r ended)
                       (let ((log (alist-get 'log r)))
                         (vikix-office--field width chars label-width (vikix-office--one-line (alist-get 'topic r))
                                              (concat (vikix-office--one-line (alist-get 'line r))
                                                      (if (member log '(nil "")) "" (concat " · " (vikix-office--one-line log))))
                                              (if (equal (alist-get 'outcome r) "released") 'shadow 'vikix-office-asks)))))
                   (vikix-office--box-bottom width chars)))
                ((eq (alist-get 'releases_kept vikix-office--data) t)
                 (insert (propertize "No release under way.\n\n" 'face 'shadow)))))
        ;; The plans under way (vikix agents plan run): a box when any has run
        ;; or been written, drawn by vikix-office--plans-box. A plan done is the
        ;; Archive's box, not this one's.
        (vikix-office--plans-box width chars owner (alist-get 'plans vikix-office--data) "Plans"))
      ;; The Archive's plans: the ones done, every desk released (plans_done),
      ;; with Edit and Log alone, above the archived desks.
      (when (eq vikix-office--page 'archive)
        (vikix-office--plans-box width chars owner (alist-get 'plans_done vikix-office--data) "Plans done"))
      (cond ((and (null rows) (eq vikix-office--page 'archive))
             (insert (if (alist-get 'plans_done vikix-office--data) "No archived desk records.\n" "Archive is empty.\n")))
            ((and (null rows) (eq vikix-office--page 'parked))
             (insert "No desk stands empty, and none was closed today.\n"))
            (t
             ;; The board's sections are always drawn, each saying when it is
             ;; empty; a board with nothing on it says where to start.
             (when (and (null rows) (eq vikix-office--page 'desks))
               (insert (propertize
                        (if (vikix-office--page-rows 'parked)
                            "Nothing runs, nothing is queued, blocked or completed today: the desks standing empty are on the Desks and closed page (K). T makes a task, N a desk.\n\n"
                          "No task yet. T makes a task, N a desk; vikix agents desk PROJECT TOPIC makes one, vikix agents worker TOPIC \"the task\" starts a worker at it.\n\n")
                        'face 'shadow)))
             (dolist (section (alist-get vikix-office--page vikix-office--page-sections))
               (vikix-office--section-box width chars owner section label-width)))))
    (when fresh (goto-char (or (vikix-office--position vikix-office--selected) (point-min))))
    (vikix-office--view-back fresh here views)
    (vikix-office--render-detail)))

(defun vikix-office--signed (width chars label-width label entry &optional text)
  "A row of ENTRY's text (or TEXT, when given), with who recorded it and
when at its end; \"Not written\" for no ENTRY."
  (if entry
      (vikix-office--signed-field width chars label-width label
                                  (or text (vikix-office--text (or (alist-get 'text entry) (alist-get 'value entry))))
                                  (alist-get 'by entry) (alist-get 'at entry))
    (vikix-office--field width chars label-width label "Not written")))
(defvar vikix-office--status-words
  '(("working" . "the agent is on the task") ("waiting" . "the agent waits for you")
    ("review" . "the agent asks you to look at its work") ("finished" . "the agent says the task is done")
    ("parked" . "set aside, to be taken up later"))
  "What each status of a handoff means, for the desk page.")
(defun vikix-office--status-text (status)
  "STATUS's value with what it means: \"review · the agent asks you to look at its work\"."
  (let* ((value (vikix-office--text (alist-get 'value status)))
         (words (alist-get value vikix-office--status-words nil nil #'equal)))
    (if words (concat value " · " words) value)))
(defun vikix-office--estimate-text (estimate row)
  "The estimate's row: where the clock stands against it (ROW's line from
Vikix, \"12 min left of 30 min\"), with what the agent assumed after the
comma of its words; the words alone without a clock."
  (let* ((text (vikix-office--text (alist-get 'text estimate)))
         (clock (alist-get 'estimate row))
         (assumed (and (string-match "," text) (string-trim (substring text (match-end 0))))))
    (cond ((member clock '(nil "")) text)
          ((member assumed '(nil "")) clock)
          (t (concat clock ", " assumed)))))

(defun vikix-office--task-record-box (width chars owner task worker &optional text)
  "The task's own record (lib/tasks.py) as a box: its identity and metadata,
the state the office recorded and the WORKER's state as observed, apart;
its TEXT when given (the task page's); the decisions; then its history
from the event log, newest first, when `vikix-office--history' is on (h),
else a line counting it."
  (let ((label-width 10))
    (vikix-office--box-top width chars (concat "Task record · " (vikix-office--text (alist-get 'id task))))
    (vikix-office--note width chars "The task apart from its desk and its agent: what the office recorded. The worker's state is what was observed, with how sure.")
    (vikix-office--field width chars label-width "Origin"
                         (concat (vikix-office--one-line (alist-get 'origin_words task)) " · priority "
                                 (vikix-office--one-line (alist-get 'priority task))))
    (let ((status (alist-get 'status task)) (blocked (alist-get 'blocked task)))
      (vikix-office--signed-field width chars label-width "State"
                                  (concat (vikix-office--one-line (alist-get 'value status))
                                          (let ((reason (alist-get 'reason status)))
                                            (if (member reason '(nil "")) "" (concat " · " (vikix-office--one-line reason))))
                                          (if (and blocked (alist-get 'on blocked))
                                              (concat " · blocked on " (vikix-office--one-line (alist-get 'on blocked))) ""))
                                  (alist-get 'by status) (alist-get 'at status)))
    (let ((d (alist-get 'desk task)))
      (vikix-office--field width chars label-width "Desk"
                           (if (and d (alist-get 'worktree d))
                               (concat (vikix-office--one-line (alist-get 'worktree d))
                                       (let ((b (alist-get 'branch d))) (if (member b '(nil "")) "" (concat " · branch " b))))
                             (let ((topic (alist-get 'topic task)))
                               (if (member topic '(nil "")) "none" (concat "none yet: the desk to make, " topic))))))
    (let ((after (alist-get 'after task)))
      (when after
        (vikix-office--field width chars label-width "After" (mapconcat #'vikix-office--text after ", "))))
    (vikix-office--field width chars label-width "Launch" (vikix-office--one-line (alist-get 'launch_words task)))
    (let ((w (vikix-office--worker-words worker)))
      (unless (string-empty-p w)
        (vikix-office--field width chars label-width "Worker" w)))
    (vikix-office--field width chars label-width "Times"
                         (format "created %s · launched %s · done %s"
                                 (vikix-office--time (alist-get 'created task))
                                 (if (alist-get 'launched task) (vikix-office--time (alist-get 'launched task)) "unknown")
                                 (if (alist-get 'done task) (vikix-office--time (alist-get 'done task)) "not yet"))
                         'shadow)
    (when text
      (vikix-office--field width chars label-width "Task" (vikix-office--text text)))
    (dolist (d (alist-get 'questions task))
      (vikix-office--field width chars label-width "Decision"
                           (concat (alist-get 'id d) ": " (alist-get 'question d)))
      (if (alist-get 'answer d)
          (vikix-office--signed-field width chars label-width "Answer"
                                      (alist-get 'text (alist-get 'answer d))
                                      (alist-get 'by (alist-get 'answer d))
                                      (alist-get 'at (alist-get 'answer d)))
        (vikix-office--line width chars
                            (lambda () (vikix-office--button "Answer…"
                                                             (lambda () (with-current-buffer owner (vikix-office-answer d))))))))
    (let ((events (alist-get 'events task)))
      (cond ((null events)
             (vikix-office--field width chars label-width "History" "No event of its own yet" 'shadow))
            ((not vikix-office--history)
             (vikix-office--field width chars label-width "History"
                                  (format "%d event%s, newest first: h shows them here (vikix agents events %s has them all)"
                                          (length events) (if (= (length events) 1) "" "s") (alist-get 'id task))
                                  'shadow))
            (t
             (vikix-office--field width chars label-width "History"
                                  (format "%d event%s, newest first (vikix agents events %s has them all); h hides them"
                                          (length events) (if (= (length events) 1) "" "s") (alist-get 'id task)))
             (dolist (e events)
               (vikix-office--field width chars label-width "" (vikix-office--event-line e) 'shadow)))))
    (vikix-office--box-bottom width chars)))
(defun vikix-office--task-page (width chars owner task)
  "The page of a task not at a desk (queued, ready, with the desk to make
named): its title, the acts the queue takes on it, and its record."
  (let ((id (alist-get 'id task)) (status (alist-get 'value (alist-get 'status task))))
    (insert (propertize (vikix-office--text (alist-get 'title task)) 'face '(:inherit variable-pitch :height 1.3 :weight bold)) "\n\n")
    (dolist (choice (cond ((equal status "queued")
                           '(("Start" . "start") ("Run next" . "next") ("Up" . "up") ("Down" . "down")
                             ("Priority +" . "priority-up") ("Priority −" . "priority-down") ("Defer" . "defer") ("Cancel…" . "cancel")))
                          ((equal status "ready") '(("Queue it" . "add") ("Priority +" . "priority-up") ("Priority −" . "priority-down") ("Cancel…" . "cancel")))
                          ((equal status "backlog") '(("Approve" . "ready") ("Cancel…" . "cancel")))
                          ((equal status "blocked") '(("Make ready" . "ready") ("Cancel…" . "cancel")))))
      (let ((action (cdr choice)))
        (vikix-office--button (car choice) (lambda () (with-current-buffer owner (vikix-office-queue-action action id))))))
    (insert "\n\n")
    (vikix-office--task-record-box width chars owner task (alist-get 'worker_state task) (alist-get 'text task))))

(defun vikix-office--render-detail ()
  (when (buffer-live-p vikix-office--detail)
    (let ((r (vikix-office--row)) (task (vikix-office--task)) (owner (current-buffer))
          (history vikix-office--history) (selected vikix-office--selected))
      (with-current-buffer vikix-office--detail
        (setq-local vikix-office--history history)
        (let* ((inhibit-read-only t)
               (fresh (or (= (point-min) (point-max)) (not (equal vikix-office--shows selected))))
               (here (vikix-office--anchor (point))) (views (vikix-office--views))
               (geometry (vikix-office--geometry)) (width (car geometry)) (chars (cdr geometry)))
          (setq vikix-office--width width vikix-office--shows selected)
          (erase-buffer)
          (cond
           ((and (not r) task) (vikix-office--task-page width chars owner task))
           ((not r) (insert "Select a desk or a task to see its page.\n"))
           (t
            (insert (propertize (vikix-office--text (alist-get 'title r)) 'face '(:inherit variable-pitch :height 1.3 :weight bold)) "\n\n")
            ;; A desk whose worktree is gone: closed today (the Closed group) or
            ;; archived. Nothing acts on it; its record can be forgotten.
            (if (vikix-office--gone-p r)
                (progn
                  (vikix-office--box-top width chars (if (alist-get 'closed r) "Closed" "Archived"))
                  (vikix-office--field width chars 0 ""
                                       (if (alist-get 'closed r)
                                           (let ((closed (alist-get 'closed r)))
                                             (concat "Desk closed"
                                                     (if (member (alist-get 'by closed) '(nil "")) ""
                                                       (concat " by " (vikix-office--text (alist-get 'by closed))))
                                                     " · " (vikix-office--time (alist-get 'at closed))
                                                     ". No action is needed; after a day it is in the Archive."))
                                         "Desk removed. No action is needed."))
                  (vikix-office--note width chars "Historical handoff below; its next action may already be completed.")
                  (when (and (eq (alist-get 'live_known r) t) (alist-get 'id (alist-get 'desk r)))
                    (vikix-office--line width chars
                                        (lambda () (vikix-office--button "Forget this record…" (lambda () (with-current-buffer owner (vikix-office-forget)))))))
                  (vikix-office--box-bottom width chars))
              (when (eq (alist-get 'live_known r) t)
                (let ((agents (alist-get 'agents r)))
                  (when (cl-some (lambda (a) (not (member (alist-get 'window a) '(nil "")))) agents)
                    (vikix-office--button "Go to agent" (lambda () (with-current-buffer owner (vikix-office-go)))))
                  (when (and (not agents) (eq (alist-get 'exists r) t) (not (vikix-office--folder-p r)))
                    (vikix-office--button "Continue…" (lambda () (with-current-buffer owner (vikix-office-continue))))
                    (vikix-office--button "New worker…" (lambda () (with-current-buffer owner (vikix-office-worker))))
                    (unless (equal (alist-get 'status r) "parked")
                      (vikix-office--button "Park" (lambda () (with-current-buffer owner (vikix-office-park)))))
                    ;; A desk that is no repository has nothing to close (no
                    ;; worktree, no branch): Done stands there instead, while
                    ;; its accepted task waits for your word.
                    (if (vikix-office--no-repository-p r)
                        (when (vikix-office--done-waits-p r)
                          (vikix-office--button "Done" (lambda () (with-current-buffer owner (vikix-office-done-desk)))))
                      (vikix-office--button "Close desk…" (lambda () (with-current-buffer owner (vikix-office-close-desk))))))
                  (when (cl-some (lambda (a) (alist-get 'process_start a)) agents)
                    (vikix-office--button "Close agent…" (lambda () (with-current-buffer owner (vikix-office-close-agent)))))
                  (when (vikix-office--worker-p r)
                    (vikix-office--button (if (alist-get 'paused r) "Go" "Pause") (lambda () (with-current-buffer owner (vikix-office-pause))))
                    ;; While the tests run, Skip tests stands where Test did (the Testing box has the log).
                    (if (vikix-office--positive (alist-get 'testing r))
                        (unless (eq (alist-get 'direct (alist-get 'tester r)) t)
                          (vikix-office--button "Skip tests" (lambda () (with-current-buffer owner (vikix-office-skip-tests)))))
                      (vikix-office--button "Test" (lambda () (with-current-buffer owner (vikix-office-test)))))
                    (when (alist-get 'reviewers vikix-office--data)
                      (vikix-office--button "Review by…" (lambda () (with-current-buffer owner (vikix-office-review)))))
                    (vikix-office--button "Tell…" (lambda () (with-current-buffer owner (vikix-office-tell)))))))
              (insert "\n\n"))
            (if (vikix-office--folder-p r)
                ;; Not a desk: no task, no handoff, no Git state to observe. The
                ;; agents are listed below; Go to agent and Close agent work as on a desk.
                (progn
                  (vikix-office--box-top width chars "Not a desk")
                  (vikix-office--field width chars 0 "" (concat "Agents running in " (vikix-office--text (alist-get 'title r))))
                  (dolist (a (alist-get 'agents r))
                    (unless (member (alist-get 'first_prompt a) '(nil ""))
                      (vikix-office--field width chars 0 ""
                                           (format "%s %s was first asked: %s" (alist-get 'agent a) (alist-get 'pid a)
                                                   (vikix-office--one-line (alist-get 'first_prompt a)))
                                           'shadow)))
                  (vikix-office--note width chars "An agent takes a desk with vikix agents sit PROJECT TOPIC from its own shell; vikix agents desk PROJECT TOPIC makes a desk, vikix agents worker TOPIC \"the task\" starts one at it.")
                  (vikix-office--box-bottom width chars))
              ;; The task's own record first (lib/tasks.py), as the board's rows are tasks.
              (let ((task (alist-get 'task_record r)))
                (when (and task (alist-get 'id task))
                  (vikix-office--task-record-box width chars owner task (alist-get 'worker_state r))))
              (vikix-office--box-top width chars "Task")
              (if (alist-get 'task r) (vikix-office--signed width chars 0 "" (alist-get 'task r))
                (vikix-office--field width chars 0 "" "No task given: the desk stands for a worker later (New worker… gives one).")
                ;; No task, but an agent you prompted in its terminal: what you first asked it.
                (dolist (a (alist-get 'agents r))
                  (unless (member (alist-get 'first_prompt a) '(nil ""))
                    (vikix-office--field width chars 0 ""
                                         (format "%s %s was first asked: %s" (alist-get 'agent a) (alist-get 'pid a)
                                                 (vikix-office--one-line (alist-get 'first_prompt a)))
                                         'shadow))))
              ;; How the last agent left (dismissed, exited, logged out), and the notes waiting for the next.
              (let ((gone (alist-get 'left r)))
                (when (and gone (alist-get 'reason gone))
                  (vikix-office--field width chars 0 ""
                                       (format "Last agent left: %s · %s · %s%s" (vikix-office--text (alist-get 'reason gone))
                                               (vikix-office--text (alist-get 'by gone)) (vikix-office--time (alist-get 'at gone))
                                               (if (numberp (alist-get 'dirty gone)) (format " · %d uncommitted then" (alist-get 'dirty gone)) ""))
                                       'shadow)))
              (when (vikix-office--positive (alist-get 'notes r))
                (vikix-office--field width chars 0 ""
                                     (format "Notes waiting for its agent: %d (delivered at its next tool call)" (alist-get 'notes r))))
              (when (eq (alist-get 'tests_off r) t)
                (vikix-office--field width chars 0 "" "Tests: not run by themselves when the worker hands in; Test runs them" 'shadow))
              (vikix-office--box-bottom width chars)
              ;; The tester at work (vikix agents test): what runs, since when, the
              ;; release it waits for, and the log's tail, the tests ended so far;
              ;; Skip tests ends it and marks the check skipped, Test log shows the whole run.
              (when (vikix-office--positive (alist-get 'testing r))
                (let ((tester (alist-get 'tester r)))
                  (vikix-office--box-top width chars "Testing")
                  (vikix-office--field width chars 0 "" (vikix-office--tester-line tester))
                  ;; The run's tests, a row each in the plan's order: ended, running and
                  ;; queued, with how long and the estimate (as prose lines they were a
                  ;; wall, 2026-10-14).
                  (dolist (run (alist-get 'progress tester))
                    (let ((tests (alist-get 'tests run)))
                      (when tests
                        (vikix-office--table width chars '("Test" "State" "Time" "Estimate" "")
                                             (mapcar #'vikix-office--test-cells tests)
                                             (mapcar #'vikix-office--test-face tests)))))
                  (let ((waiting (alist-get 'waiting tester)))
                    (unless (member waiting '(nil ""))
                      (vikix-office--field width chars 0 ""
                                           (concat "Waiting for the release of " (vikix-office--one-line waiting)
                                                   " to finish its tests first; the run starts after")
                                           'shadow)))
                  (when (eq (alist-get 'direct tester) t)
                    (vikix-office--field width chars 0 "" "Started by the worker; output and stopping belong to its terminal" 'shadow))
                  (let ((tail (alist-get 'tail tester)))
                    (if (null tail)
                        (unless (or (alist-get 'progress tester) (and (alist-get 'waiting tester) (not (member (alist-get 'waiting tester) '(nil "")))))
                          (vikix-office--field width chars 0 "" "No test has ended yet" 'shadow))
                      (vikix-office--note width chars "The last lines of the run: each test's output comes whole when it ends.")
                      (dolist (line tail)
                        (vikix-office--field width chars 0 "" (vikix-office--one-line line) 'shadow))))
                  (vikix-office--line width chars
                                      (lambda ()
                                        (unless (eq (alist-get 'direct (alist-get 'tester r)) t)
                          (vikix-office--button "Skip tests" (lambda () (with-current-buffer owner (vikix-office-skip-tests)))))
                                        (unless (eq (alist-get 'direct tester) t)
                                          (vikix-office--button "Test log" (lambda () (with-current-buffer owner (vikix-office-test-log)))))))
                  (vikix-office--box-bottom width chars)))
              (vikix-office--box-top width chars "What the agent says")
              (vikix-office--note width chars "The agent's own account of its work, which Vikix doesn't check. A status of review asks you to look; nothing is merged by it.")
              (let ((handoff (alist-get 'handoff r)) (label-width 12))
                ;; Where the work stands, in the agent's words: the status with what it
                ;; means, the estimate against the clock, the summary and the next step;
                ;; each row signed at its end. Nothing of them yet is one line, not three.
                (if (not (or (alist-get 'status handoff) (alist-get 'summary handoff) (alist-get 'next handoff)))
                    (vikix-office--field width chars 0 "" "No handoff yet: the agent hasn't written where its work stands.")
                  (vikix-office--signed width chars label-width "Status" (alist-get 'status handoff)
                                        (vikix-office--status-text (alist-get 'status handoff)))
                  (let ((estimate (alist-get 'estimate handoff)))
                    (when estimate
                      (vikix-office--signed width chars label-width "Estimate" estimate (vikix-office--estimate-text estimate r))))
                  (vikix-office--signed width chars label-width "Summary" (alist-get 'summary handoff))
                  (vikix-office--signed width chars label-width "Next" (alist-get 'next handoff)))
                ;; The hand-in: the criteria with their ticks, the decisions, the
                ;; defects and the review findings, each item signed.
                (let ((acceptance (alist-get 'acceptance handoff)))
                  (when acceptance
                    (let* ((items (alist-get 'items acceptance))
                           (done (cl-count-if (lambda (i) (eq (alist-get 'done i) t)) items)))
                      (vikix-office--signed-field width chars label-width "Acceptance"
                                                  (format "%d of %d done, as the agent ticks them; the criteria are yours"
                                                          done (length items))
                                                  (alist-get 'by acceptance) (alist-get 'at acceptance))
                      (dolist (i items)
                        (let ((text (concat (if (eq (alist-get 'done i) t) "[x] " "[ ] ")
                                            (vikix-office--one-line (alist-get 'text i)))))
                          (if (eq (alist-get 'done i) t)
                              (vikix-office--signed-field width chars label-width (vikix-office--bullet label-width) text
                                                          (alist-get 'done_by i) (alist-get 'done_at i))
                            (vikix-office--field width chars label-width (vikix-office--bullet label-width) text)))))))
                ;; Each list under a line saying what it is and how it stands, its items signed.
                (dolist (list '((decisions "Decided" nil "%d choice%s made by the agent, which the next worker keeps to")
                                (defects "Defects" "closed" "%d open of %d the agent knows of")
                                (review "Review" "addressed" "%d open of %d finding%s from a review")))
                  (let ((items (alist-get (car list) handoff)))
                    (when items
                      (vikix-office--field width chars label-width (nth 1 list)
                                           (if (nth 2 list)
                                               (format (nth 3 list)
                                                       (cl-count-if (lambda (i) (eq (alist-get 'open i) t)) items) (length items)
                                                       (if (= (length items) 1) "" "s"))
                                             (format (nth 3 list) (length items) (if (= (length items) 1) "" "s"))))
                      (dolist (i items)
                        (vikix-office--signed-field width chars label-width (vikix-office--bullet label-width)
                                                    (concat (cond ((null (nth 2 list)) "")
                                                                  ((eq (alist-get 'open i) t) "open: ")
                                                                  (t (concat (nth 2 list) ": ")))
                                                            (let ((where (alist-get 'where i)))
                                                              (if (member where '(nil "")) "" (concat (vikix-office--text where) " ")))
                                                            (vikix-office--one-line (alist-get 'text i)))
                                                    (alist-get 'by i) (alist-get 'at i)))))))
              (vikix-office--box-bottom width chars)
              ;; The desk's workers before this task, newest first: the record's history.
              (let ((workers (alist-get 'workers r)))
                (when workers
                  (vikix-office--box-top width chars (format "Workers before this one · %d" (length workers)))
                  (vikix-office--note width chars "Each task before, how it ended and the agent's last word on it.")
                  (dolist (w workers)
                    (vikix-office--field width chars 0 "" (vikix-office--worker-line w))
                    (vikix-office--field width chars 0 ""
                                         (concat (vikix-office--text (alist-get 'by w)) " · ended " (vikix-office--time (alist-get 'ended w))
                                                 (let ((summary (alist-get 'summary w)))
                                                   (if (member summary '(nil "")) "" (concat " · " (vikix-office--one-line summary)))))
                                         'shadow))
                  (vikix-office--box-bottom width chars)))
              (let ((now (alist-get 'now r)) (label-width 13))
                (vikix-office--box-top width chars (concat "Observed Git state · " (vikix-office--time (alist-get 'at now))))
                (vikix-office--field width chars label-width "Worktree" (vikix-office--text (alist-get 'worktree (alist-get 'desk r))))
                (when (eq (alist-get 'exists r) :false)
                  (vikix-office--field width chars label-width "" "Worktree removed; record retained" 'shadow))
                (vikix-office--field width chars label-width "Branch" (vikix-office--text (alist-get 'branch now)))
                (vikix-office--field width chars label-width "Commit" (vikix-office--text (alist-get 'commit now)))
                (vikix-office--field width chars label-width "Uncommitted" (vikix-office--text (alist-get 'dirty now)))
                ;; What the branch changed against the base and the commits past it,
                ;; read from git into the handoff at its last write (signed vikix).
                (let* ((handoff (alist-get 'handoff r))
                       (changed (alist-get 'changed handoff)) (commits (alist-get 'commits handoff)))
                  (when changed
                    (let* ((files (alist-get 'files changed))
                           (more (or (alist-get 'more changed) 0))
                           (base (alist-get 'base changed)))
                      (vikix-office--field width chars label-width "Changed"
                                           (format "%d file%s%s · %s" (+ (length files) more) (if (= (+ (length files) more) 1) "" "s")
                                                   (if (member base '(nil "")) " (uncommitted only: no base)"
                                                     (concat " against " (substring base 0 (min 7 (length base)))))
                                                   (vikix-office--time (alist-get 'at changed))))
                      (dolist (f (seq-take files 20))
                        (vikix-office--field width chars label-width ""
                                             (format "+%s -%s %s%s" (or (alist-get 'add f) 0) (or (alist-get 'del f) 0)
                                                     (vikix-office--text (alist-get 'path f))
                                                     (cond ((eq (alist-get 'new f) t) " (new, uncommitted)")
                                                           ((eq (alist-get 'uncommitted f) t) " (uncommitted)")
                                                           (t "")))
                                             'shadow))
                      (when (> (+ (length files) more) 20)
                        (vikix-office--field width chars label-width "" (format "… and %d more" (- (+ (length files) more) 20)) 'shadow))))
                  (when (and commits (alist-get 'list commits))
                    (let* ((list (alist-get 'list commits)) (more (or (alist-get 'more commits) 0))
                           (base (vikix-office--text (alist-get 'base commits))))
                      (vikix-office--field width chars label-width "Commits"
                                           (format "%d past %s" (+ (length list) more) (substring base 0 (min 7 (length base)))))
                      (dolist (c (last list 10))
                        (vikix-office--field width chars label-width ""
                                             (concat (vikix-office--text (alist-get 'hash c)) " " (vikix-office--one-line (alist-get 'subject c)))
                                             'shadow)))))
                (let ((release (alist-get 'release r)))
                  (unless (member release '(nil ""))
                    (vikix-office--field width chars label-width "Release" (vikix-office--one-line release))))
                (vikix-office--box-bottom width chars))
              (vikix-office--box-top width chars "Reported checks")
              (vikix-office--note width chars "Freshness compares code, not the truth of the report.")
              (unless (alist-get 'checks r) (vikix-office--field width chars 0 "" "No checks recorded"))
              (dolist (c (alist-get 'checks r))
                (let ((label-width 9))
                  (vikix-office--field width chars label-width
                                       (cond ((eq (alist-get 'skipped c) t) (propertize "skipped" 'face 'warning))
                                             ((equal (alist-get 'outcome c) "unchecked") (propertize "not checked" 'face 'error))
                                             ((equal (alist-get 'outcome c) "uncovered") (propertize "no test covers it" 'face 'warning))
                                             ((eq (alist-get 'ok c) t) (propertize "passed" 'face 'success))
                                             (t (propertize "failed" 'face 'error)))
                                       (vikix-office--text (alist-get 'name c)))
                  (vikix-office--field width chars label-width ""
                                       (concat (vikix-office--text (alist-get 'freshness c)) " · "
                                               (vikix-office--text (alist-get 'by c)) " · " (vikix-office--time (alist-get 'at c)))
                                       'shadow)
                  (vikix-office--field width chars label-width ""
                                       (concat "tested " (vikix-office--text (alist-get 'commit c))
                                               " · dirty " (vikix-office--text (alist-get 'dirty c)))
                                       'shadow)))
              (vikix-office--box-bottom width chars))
            (vikix-office--box-top width chars "Live agents")
            (let* ((agents (alist-get 'agents r))
                   (labels (mapcar (lambda (a) (format "%s %s" (alist-get 'agent a) (alist-get 'pid a))) agents))
                   (label-width (vikix-office--label-width labels 8)))
              (cond ((eq (alist-get 'live_known r) :false)
                     (vikix-office--field width chars 0 "" "Unknown — live discovery unavailable"))
                    ((null agents) (vikix-office--field width chars 0 "" "None observed")))
              (cl-mapc (lambda (a label)
                         (vikix-office--field width chars label-width label
                                              (format "%s · %s%s" (vikix-office--agent-workspace a)
                                                      (vikix-office--one-line (alist-get 'doing a))
                                                      ;; Its window's name on the desktop: the desk and the provider.
                                                      (if (member (alist-get 'desk_title a) '(nil ""))
                                                          "" (concat " · " (vikix-office--one-line (alist-get 'desk_title a))))
                                                      ;; Shells it left sleeping in a loop (vikix agents tidy).
                                                      (let ((idle (alist-get 'idle_shells a)))
                                                        (if (and idle (> (length idle) 0))
                                                            (format " · %d shell%s asleep in a loop (vikix agents tidy)"
                                                                    (length idle) (if (= (length idle) 1) "" "s"))
                                                          "")))
                                              ;; In the colour its terminal has on the desktop.
                                              (vikix-office--attention-face (alist-get 'attention a)))
                         (let ((said (if (member (alist-get 'window a) '(nil "")) "No desktop window" (or (alist-get 'said a) ""))))
                           (unless (string-empty-p said)
                             (vikix-office--field width chars label-width "" said 'shadow)))
                         ;; What you asked it last, in its terminal (its prompt hook's note).
                         (unless (member (alist-get 'prompt a) '(nil ""))
                           (vikix-office--field width chars label-width ""
                                                (concat "prompted at " (vikix-office--clock (alist-get 'prompt_at a)) ": "
                                                        (vikix-office--one-line (alist-get 'prompt a)))
                                                'shadow)))
                       agents labels))
            (vikix-office--box-bottom width chars)
            (unless (vikix-office--folder-p r)
              (vikix-office--box-top width chars "Saved conversations")
              (vikix-office--note width chars "Whether each provider's store still has it.")
              (let* ((sessions (alist-get 'sessions r))
                     (labels (mapcar (lambda (s) (vikix-office--text (alist-get 'provider s))) sessions))
                     (label-width (vikix-office--label-width labels 8)))
                (unless sessions
                  (vikix-office--field width chars 0 ""
                                       (if (eq (alist-get 'archived r) t) "None recorded"
                                         "None recorded; Continue offers an explicit fresh start")))
                (cl-mapc (lambda (s label)
                           (vikix-office--field width chars label-width label
                                                (format "%s · %s" (alist-get 'id s)
                                                        (pcase (alist-get 'available s) ('t "available") (:false "missing") (_ "unknown"))))
                           (vikix-office--field width chars label-width ""
                                                (format "%s · %s" (alist-get 'by s) (vikix-office--time (alist-get 'at s)))
                                                'shadow))
                         sessions labels))
              (vikix-office--box-bottom width chars))))
          (when fresh (goto-char (point-min)))
          (vikix-office--view-back fresh here views))))))

(defun vikix-office--track ()
  (when-let* ((id (get-text-property (point) 'office-id)))
    (unless (equal id vikix-office--selected)
      (setq vikix-office--selected id)
      (when (buffer-live-p vikix-office--detail)
        (with-current-buffer vikix-office--detail (goto-char (point-min))))
      (vikix-office--render-detail))))
(defun vikix-office-details ()
  "The desk pane, selected: back in its window when a file or the guide took it."
  (interactive)
  (vikix-office--track)
  (when-let* ((window (vikix-office--pane-window)))
    (unless (eq (window-buffer window) vikix-office--detail) (set-window-buffer window vikix-office--detail))
    (select-window window)))
(defun vikix-office-next (direction)
  (let* ((rows (vikix-office--rows))
         (ids (mapcar (lambda (r) (alist-get 'id r)) rows))
         (index (or (cl-position vikix-office--selected ids :test #'equal) 0))
         (id (nth (max 0 (min (1- (length ids)) (+ index direction))) ids)))
    (when id
      (goto-char (vikix-office--position id))
      (vikix-office--track))))

(defun vikix-office--act (args &optional then)
  "Run the backend with ARGS, its answer in the header line, where it stays
over the refreshes that follow; THEN, when given, after a success."
  (when (process-live-p vikix-office--action) (user-error "An Office action is still running"))
  (setq vikix-office--said nil)
  (vikix-office--request args 'vikix-office--action
                         (lambda (output error)
                           (setq vikix-office--said (and (not error) (string-trim output)))
                           (when (equal vikix-office--said "") (setq vikix-office--said nil))
                           (vikix-office--notice (or error vikix-office--said "Done"))
                           (when (and then (not error)) (funcall then)))))

(defun vikix-office-sort ()
  "The next order for Running and Completed: launch order (oldest first),
newest first, created, last activity, priority, status, project, provider."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((sorts (or (alist-get 'sorts (alist-get 'board vikix-office--data)) vikix-office--sorts))
           (i (or (cl-position vikix-office--sort sorts :test #'equal) 0)))
      (setq vikix-office--sort (nth (% (1+ i) (length sorts)) sorts))
      (vikix-office--render)
      (vikix-office--notice (concat "Running and Completed sorted by "
                                    (or (cdr (assoc vikix-office--sort vikix-office--sort-words)) vikix-office--sort)
                                    "; the Queue stays in queue order")))))
(defun vikix-office-history ()
  "Show the task's history on its page, or hide it again."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (unless (vikix-office--task) (user-error "No task record here: select a task"))
    (setq vikix-office--history (not vikix-office--history))
    (vikix-office--render-detail)
    (vikix-office--notice (if vikix-office--history "The task's history is on its page, newest first" "The task's history is folded; h shows it"))))
(defun vikix-office-section (n)
  "Go to the board's section N (1 Needs attention, 2 Running, 3 Queue, 4 Blocked, 5 Completed), its first row selected."
  (interactive "p")
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((name (car (rassq n vikix-office--section-numbers))))
      (unless name (user-error "The sections are 1 to 5"))
      (unless (eq vikix-office--page 'desks) (vikix-office-show-page 'desks))
      (let ((position (point-min)) found)
        (while (and (not found) (< position (point-max)))
          (if (equal (get-text-property position 'vikix-office-section) name) (setq found position)
            (setq position (next-single-property-change position 'vikix-office-section nil (point-max)))))
        (unless found (user-error "No %s on this page" name))
        (goto-char found)
        (let ((first (car (vikix-office--section-rows name))))
          (when first
            (setq vikix-office--selected (alist-get 'id first))
            (goto-char (or (vikix-office--position vikix-office--selected) found))
            (vikix-office--render-detail)))
        (when-let* ((window (get-buffer-window (current-buffer) t)))
          (set-window-start window (save-excursion (goto-char found) (line-beginning-position))))))))
(defun vikix-office--review-desk ()
  "The selected task's desk, for accepting its review or sending it back."
  (let* ((task (vikix-office--task)) (r (vikix-office--row)) (status (alist-get 'value (alist-get 'status task))))
    (unless task (user-error "Select a task first"))
    (unless (equal status "needs review") (user-error "This task is not waiting for review (it is %s)" (or status "unrecorded")))
    (unless (and r (vikix-office--worker-p r)) (user-error "This task's desk doesn't stand: nothing to accept"))
    (alist-get 'id r)))
(defun vikix-office-accept ()
  "Accept the selected task's review: ready for release (after fresh passing tests)."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((desk (vikix-office--review-desk)))
      (vikix-office--act (list "office" "--accept" desk) #'vikix-office-refresh))))
(defun vikix-office-back ()
  "Send the selected task's review back to work, with a note of what needs changing."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((desk (vikix-office--review-desk))
           (text (string-trim (read-string "What needs changing? "))))
      (when (string-empty-p text) (user-error "Say what needs changing"))
      (vikix-office--act (list "office" "--back" desk text) #'vikix-office-refresh))))

(defun vikix-office-show-page (page)
  "Show PAGE (`desks', the board; `parked', the desks and closed; `archive'), its first row selected."
  (with-current-buffer (vikix-office--owner-buffer)
    (setq vikix-office--page page
          vikix-office--selected nil
          vikix-office--fresh t)
    (vikix-office--render)))
(defun vikix-office--page-shown ()
  "The page the Office shows, asked of the Office's buffer (the desk pane has the same keys)."
  (buffer-local-value 'vikix-office--page (vikix-office--owner-buffer)))
(defun vikix-office-toggle-archive ()
  "The Archive, or back to the desks from any other page."
  (interactive)
  (vikix-office-show-page (if (eq (vikix-office--page-shown) 'archive) 'desks 'archive)))
(defun vikix-office-toggle-parked ()
  "The Desks and closed page, or back to the board from any other page."
  (interactive)
  (vikix-office-show-page (if (eq (vikix-office--page-shown) 'parked) 'desks 'parked)))

(defun vikix-office-purge-archive ()
  "Permanently remove the archived handoff records shown in this snapshot."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (unless (and (eq (alist-get 'live_known vikix-office--data) t)
                 (not (alist-get 'errors vikix-office--data)))
      (user-error "Discovery unavailable; refresh before purging"))
    (let ((records (alist-get 'archive vikix-office--data))
          (token (alist-get 'archive_token vikix-office--data)))
      (unless records (user-error "Archive is empty"))
      (unless token (user-error "Refresh before purging"))
      (when (process-live-p vikix-office--action) (user-error "An Office action is still running"))
      (when (yes-or-no-p (format "Permanently purge %d archived desk records, including tasks, handoffs and checks? Project files and provider conversations stay. " (length records)))
        (vikix-office--request
         (list "office" "--purge-archive" token) 'vikix-office--action
         (lambda (output error)
           (if error (vikix-office--notice error)
             (message "%s" (string-trim output))
             (vikix-office-refresh))))))))
(defun vikix-office--gone-p (r)
  "A desk whose worktree is gone: archived, or closed today (the Closed group)."
  (and r (or (eq (alist-get 'archived r) t) (alist-get 'closed r)) t))

(defun vikix-office-forget ()
  "Remove the selected removed desk's record (archived, or closed today).
Files, branches and saved conversations stay."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((r (vikix-office--row)) (id (alist-get 'id (alist-get 'desk r))))
      (unless r (user-error "Select a desk first"))
      (unless (vikix-office--gone-p r) (user-error "Only a removed desk's record can be forgotten: close a desk that stands"))
      (unless (eq (alist-get 'live_known vikix-office--data) t) (user-error "Live activity unknown; refresh first"))
      (unless (stringp id) (user-error "This desk has no record"))
      (when (process-live-p vikix-office--action) (user-error "An Office action is still running"))
      (when (yes-or-no-p (format "Forget the record of %s? Its task, handoff and checks go; files, branches and saved conversations stay. "
                                 (alist-get 'worktree (alist-get 'desk r))))
        (vikix-office--request
         (list "office" "--forget" id) 'vikix-office--action
         (lambda (output error)
           (if error (vikix-office--notice error)
             (message "%s" (string-trim output))
             (vikix-office-refresh))))))))
(defun vikix-office-go ()
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (when (eq (alist-get 'live_known vikix-office--data) :false) (user-error "Live activity unknown; refresh first"))
    (let* ((agents (alist-get 'agents (vikix-office--row)))
           (choices (mapcar (lambda (a) (cons (format "%s %s · workspace %s%s" (alist-get 'agent a) (alist-get 'pid a)
                                                      (alist-get 'workspace a)
                                                      (if (member (alist-get 'window a) '(nil "")) " · no window" "")) a)) agents))
           (a (if (= (length agents) 1) (car agents)
                (cdr (assoc (completing-read "Go to agent: " choices nil t) choices)))))
      (unless a (user-error "No live agent at this desk"))
      (when (member (alist-get 'window a) '(nil "")) (user-error "This agent has no desktop window"))
      (vikix-office--act (list "office" "--go" (number-to-string (alist-get 'pid a)))))))
(defun vikix-office-close-agent ()
  "Stop a selected agent, keeping its desk and files."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (unless (eq (alist-get 'live_known vikix-office--data) t)
      (user-error "Live activity unknown; refresh first"))
    (let* ((r (vikix-office--row))
           (agents (alist-get 'agents r))
           (choices (mapcar (lambda (a)
                              (cons (format "%s %s · %s" (alist-get 'agent a)
                                            (alist-get 'pid a) (alist-get 'doing a)) a)) agents))
           (a (cond ((null agents) (user-error "No live agent at this desk"))
                    ((= (length agents) 1) (car agents))
                    (t (cdr (assoc (completing-read "Close agent: " choices nil t) choices))))))
      (unless (alist-get 'process_start a)
        (user-error "Agent identity unavailable; refresh first"))
      (when (yes-or-no-p (format "Close %s %s at %s? Running work will stop; desk and files stay. "
                                 (alist-get 'agent a) (alist-get 'pid a)
                                 (alist-get 'worktree (alist-get 'desk r))))
        (vikix-office--act (list "office" "--close-agent"
                                (number-to-string (alist-get 'pid a))
                                (alist-get 'process_start a)))))))

(defun vikix-office--worker-row ()
  "The selected desk, for a worker's action; a user error otherwise."
  (let ((r (vikix-office--row)))
    (unless r (user-error "Select a desk first"))
    (unless (vikix-office--worker-p r) (user-error "Not a standing desk: nothing to do here"))
    (when (eq (alist-get 'live_known vikix-office--data) :false) (user-error "Live activity unknown; refresh first"))
    r))
(defun vikix-office-park ()
  "Keep the selected desk aside, to be started later: its status parked
\(vikix agents park), so it is listed under Parked however its agent left it."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((r (vikix-office--worker-row)))
      (when (alist-get 'agents r) (user-error "An agent is at this desk: it counts as working until it goes"))
      (vikix-office--act (list "office" "--park" (alist-get 'id r)) #'vikix-office-refresh))))

(defun vikix-office-pause ()
  "Pause the selected desk's agent at its next tool call, or let a paused one go."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((r (vikix-office--worker-row)))
      (vikix-office--act (list "office" "--pause" (alist-get 'id r)) #'vikix-office-refresh))))
(defun vikix-office-test ()
  "Run the selected desk's tests; the result goes into its handoff and its agent's inbox."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((r (vikix-office--worker-row)))
      (vikix-office--act (list "office" "--test" (alist-get 'id r)) #'vikix-office-refresh))))
(defun vikix-office-skip-tests ()
  "End the selected desk's tests, running, without waiting for them: the
check is marked skipped (a plan's chain goes on; the release runs its own)."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((r (vikix-office--worker-row)))
      (unless (vikix-office--positive (alist-get 'testing r)) (user-error "No tests run at this desk now"))
      (when (eq (alist-get 'direct (alist-get 'tester r)) t)
        (user-error "The worker started this run directly; its terminal owns stopping it"))
      (vikix-office--act (list "office" "--skip" (alist-get 'id r)) #'vikix-office-refresh))))
(defun vikix-office-test-log ()
  "The selected desk's test run, as it is so far, in the desk pane (read-only,
following the file as it grows); RET on a desk brings the pane back."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((r (vikix-office--worker-row))
           (log (alist-get 'log (alist-get 'tester r))))
      (when (member log '(nil "")) (user-error "No tests run at this desk now"))
      (unless (file-readable-p log) (user-error "The run has written nothing yet"))
      (let ((buffer (find-file-noselect log)))
        (with-current-buffer buffer
          (read-only-mode 1)
          (auto-revert-tail-mode 1))
        (vikix-office--show-buffer buffer)
        (goto-char (point-max))
        (message "The run so far; RET on a desk brings its pane back")))))
(defun vikix-office-review ()
  "Have another provider review the selected desk's last commit, read-only;
its findings go into the handoff and the agent's inbox."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((r (vikix-office--worker-row))
           (offered (mapcar #'identity (alist-get 'reviewers vikix-office--data))))
      (unless offered (user-error "No reviewer is installed here (codex or claude)"))
      (let ((who (if (cdr offered)
                     (completing-read (format "Review %s by: " (vikix-office--text (alist-get 'title r))) offered nil t)
                   (car offered))))
        (when (string-empty-p who) (user-error "Review by which? %s" (string-join offered ", ")))
        (vikix-office--act (list "office" "--review" (alist-get 'id r) who) #'vikix-office-refresh)))))
(defun vikix-office-tell ()
  "Leave the selected desk's agent a note, delivered at its next tool call."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((r (vikix-office--worker-row))
           (text (string-trim (read-string (format "Note for the agent at %s: " (vikix-office--text (alist-get 'title r)))))))
      (when (string-empty-p text) (user-error "A note needs words"))
      (vikix-office--act (list "office" "--tell" (alist-get 'id r) text) #'vikix-office-refresh))))

(defun vikix-office-close-desk ()
  "Close the selected desk: its worktree removed, its branch deleted when its work is in.
Offered for a desk with nobody at it; files uncommitted there are thrown
away only on a second, separate yes. A desk that is no git repository has
nothing to close: there this is Done, when its accepted task waits."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((r (vikix-office--worker-row)) (folder (alist-get 'worktree (alist-get 'desk r)))
           (dirty (alist-get 'dirty (alist-get 'now r))) force)
      (when (alist-get 'agents r) (user-error "An agent is at this desk: Close agent first, or let it finish"))
      (cond
       ((and (vikix-office--no-repository-p r) (vikix-office--done-waits-p r))
        (vikix-office-done-desk))
       ((vikix-office--no-repository-p r)
        (user-error "No git repository at this desk: nothing to close, and no task waits here"))
       (t
        (when (process-live-p vikix-office--action) (user-error "An Office action is still running"))
        (when (and (numberp dirty) (> dirty 0))
          (unless (yes-or-no-p (format "%d file%s uncommitted in %s. Throw them away and close the desk? "
                                       dirty (if (= dirty 1) "" "s") folder))
            (user-error "Not closed: commit there first, or say yes to throw the files away"))
          (setq force t))
        (unless (yes-or-no-p (format "Close the desk %s? Its worktree is removed; its branch is deleted when its work is in%s. "
                                     folder (if force ", and thrown away otherwise" " and kept otherwise")))
          (user-error "Not closed"))
        (vikix-office--act (append (list "office" "--close-desk" folder) (and force '("--force"))) #'vikix-office-refresh))))))

(defun vikix-office-done-desk ()
  "Mark the selected desk's accepted task done, with no release.
For a desk that is no git repository, where Close desk has nothing to
close: its work (notes, a review) is in place already."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((r (vikix-office--worker-row)))
      (when (alist-get 'agents r) (user-error "An agent is at this desk: let it finish first"))
      (unless (vikix-office--no-repository-p r)
        (user-error "This desk is a worktree: Release its task, or Close desk (C)"))
      (unless (vikix-office--done-waits-p r) (user-error "No accepted task waits at this desk"))
      (when (process-live-p vikix-office--action) (user-error "An Office action is still running"))
      (vikix-office--act (list "office" "--done" (alist-get 'id r)) #'vikix-office-refresh))))

(defun vikix-office-continue ()
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let* ((r (vikix-office--row)) (plans (alist-get 'resume r)) choices)
      (unless r (user-error "Select a desk first"))
      (when (vikix-office--folder-p r) (user-error "Not a desk: nothing to continue in a plain folder (vikix agents sit PROJECT TOPIC seats an agent)"))
      (when (eq (alist-get 'exists r) :false) (user-error "Worktree removed; the record is retained"))
      (when (eq (alist-get 'live_known vikix-office--data) :false) (user-error "Live activity unknown; refresh first"))
      (when (alist-get 'agents r) (user-error "An agent is already here; use Go to agent"))
      ;; A task accepted (ready for release) or done: a fresh conversation would be
      ;; handed it again and do it over (2026-10-22: a monthly review ran twice that
      ;; way). The choice says so, asks, and passes --again; a saved conversation goes on.
      (let* ((state (alist-get 'value (alist-get 'status (alist-get 'task_record r))))
             (over (and (member state '("ready for release" "completed" "cancelled")) state))
             (fresh (append '("--fresh") (and over '("--again"))))
             (fresh-words (if over (format " · the task is %s: it would be done over" over) "")))
        (dolist (entry plans)
          (let* ((provider (symbol-name (car entry))) (plan (cdr entry))
                 (base (list "resume" (alist-get 'worktree (alist-get 'desk r)) "--use" provider)))
            (when (equal (alist-get 'mode plan) "resumed")
              (push (cons (format "Resume %s · saved %s" provider (alist-get 'id (alist-get 'session plan)))
                          (append base (list "--require-saved" "--expect-session" (alist-get 'id (alist-get 'session plan))))) choices))
            (push (cons (format "Start fresh with %s · %s%s" provider (alist-get 'why plan) fresh-words)
                        (append base fresh)) choices)))
        ;; Other providers are explicitly fresh; never choose an unrecorded session.
        (dolist (provider '("claude" "codex" "opencode" "gemini" "antigravity" "aider"))
          (unless (assq (intern provider) plans)
            (push (cons (concat "Start fresh with " provider fresh-words)
                        (append (list "resume" (alist-get 'worktree (alist-get 'desk r)) "--use" provider) fresh)) choices)))
        (let* ((pick (completing-read "Continue (choose conversation or fresh start): " (reverse choices) nil t))
               (args (cdr (assoc pick choices))))
          (when (and over (member "--again" args)
                     (not (yes-or-no-p (format "This desk's task is %s: a fresh agent would be given it again and do it over. Start it anyway? " over))))
            (user-error "Not started"))
          (vikix-office--act args))))))


;; New desk and Worker: a form each. A desk is the place (vikix agents desk:
;; the project, a topic for its worktree and branch, and a task when a
;; worker is wanted at it at once); a worker is an agent on a task at a
;; desk that stands (vikix agents worker). The worker's words are boxes to
;; tick: which agent, on a model on this laptop, may push as you (your SSH
;; agent goes with it), no tests by themselves when it hands in, and a row
;; of three for the mode (how free a Codex worker is), the house default
;; shown as picked and sent only when another is chosen. The form is
;; widget.el's, drawn in the desk pane's window, so the terminal has it as
;; the frame does; what it offers (the projects, the agents) comes from the
;; backend's office --form, asked when the form opens, never kept.
(defun vikix-office--plan-file-p (file)
  "FILE is a plan's file the snapshot names, never a word of anyone's."
  (and (stringp file) (not (string-empty-p file))
       (cl-some (lambda (p) (equal (alist-get 'file p) file)) (alist-get 'plans vikix-office--data))))
(defun vikix-office-plan-act (verb file)
  "VERB (run, pause, stop) on the plan FILE, through vikix agents plan; the
answer in the header line, the Office refreshed. run starts a draft, or
carries a paused or stopped plan on, as the command does."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (unless (member verb '("run" "pause" "stop")) (user-error "A plan is run, paused or stopped"))
    (unless (vikix-office--plan-file-p file) (user-error "Not a plan the Office knows"))
    (vikix-office--act (list "plan" verb file) #'vikix-office-refresh)))
(defun vikix-office-plan-log (file)
  "What the plan FILE's runner did, in the desk pane's window."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (unless (vikix-office--plan-file-p file) (user-error "Not a plan the Office knows"))
    (let ((owner (current-buffer)))
      (vikix-office--request
       (list "plan" "log" file) 'vikix-office--action
       (lambda (output error)
         (if error (vikix-office--notice error)
           (let ((buffer (get-buffer-create "*Office plan log*")))
             (with-current-buffer buffer
               (let ((inhibit-read-only t)) (erase-buffer) (insert output))
               (special-mode)
               (goto-char (point-max)))
             (with-current-buffer owner (vikix-office--show-buffer buffer)))))))))
(defun vikix-office--pane-window ()
  "The desk pane's window in the Office's frame: the one showing it, else the
frame's other window (a plan's file, a log or the guide was shown there),
or nil."
  (when (buffer-live-p vikix-office--detail)
    (or (get-buffer-window vikix-office--detail vikix-office--frame)
        (let ((owner (current-buffer)))
          (cl-find-if (lambda (w) (not (eq (window-buffer w) owner)))
                      (window-list vikix-office--frame 'no-minibuf))))))
(defun vikix-office--show-buffer (buffer)
  "BUFFER in the desk pane's window (the pane comes back with RET on a desk), else another window."
  (let ((window (vikix-office--pane-window)))
    (if (window-live-p window)
        (progn (set-window-buffer window buffer) (select-window window))
      (pop-to-buffer buffer))))
(defun vikix-office-show-file (file)
  "Open the plan FILE to edit, in the desk pane's window: its EDIT: lines
are yours to write; saved, the Plans box offers its Run."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (unless (vikix-office--plan-file-p file) (user-error "Not a plan the Office knows"))
    (vikix-office--show-buffer (find-file-noselect file))
    (message "The plan's file: write its EDIT: lines in your words, save (C-x C-s); Run is in the Plans box")))
(defun vikix-office--guide-file ()
  "The Vikix manual as 40-config installs it (vikix update core writes it)."
  (expand-file-name "info/vikix.info" (or (getenv "XDG_DATA_HOME") "~/.local/share")))
(defun vikix-office-guide (&optional node)
  "The Office's chapter of the Vikix manual (info vikix), in the desk pane's
window; NODE names another node of it (\"A plan\" for the plans)."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((file (vikix-office--guide-file)) (window (vikix-office--pane-window)))
      (unless (file-readable-p file)
        (user-error "The Vikix manual isn't installed here (%s): vikix update core writes it" (abbreviate-file-name file)))
      (require 'info)
      (if (window-live-p window)
          (with-selected-window window (info (format "(%s) %s" file (or node "The Office"))))
        (info (format "(%s) %s" file (or node "The Office")))))))

(defvar-local vikix-office--form nil
  "The open form: its owner, the desk it is for (nil for a new one), what the backend offered, its widgets by name, the window it took.")

(defun vikix-office-new-desk ()
  "Make a desk, and a worker at it when a task is given: a form."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (when (eq (alist-get 'live_known vikix-office--data) :false) (user-error "Live activity unknown; refresh first"))
    (vikix-office--form-open nil)))
(defun vikix-office-worker ()
  "Start a worker at the selected desk, on a task: a form."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((r (vikix-office--worker-row)))
      (when (alist-get 'agents r)
        (user-error "An agent is at this desk already, and a desk takes its workers one at a time: Tell leaves it a note, Close agent ends it"))
      (vikix-office--form-open r))))
(defun vikix-office-new-plan ()
  "Write a plan from a template, for a project: a form. The file opens here
for its tasks' words, and the Plans box runs it."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (vikix-office--form-open 'plan)))
(defun vikix-office-new-project ()
  "Make a project: a folder under ~/src with a log, a repository, or one on GitHub pushed: a form."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (vikix-office--form-open 'project)))
(defun vikix-office--form-open (desk)
  "Ask the backend what the form offers, then draw it for DESK, a row, a new desk with nil, a plan with `plan', a project with `project', a task with `task'."
  (when (process-live-p vikix-office--action) (user-error "An Office action is still running"))
  (let ((owner (current-buffer)))
    (vikix-office--notice (concat (pcase desk ('plan "New plan") ('project "New project") ('task "New task") ('nil "New desk") (_ "New worker"))
                                  (pcase desk
                                    ('plan ": asking which projects and templates there are…")
                                    ('project ": asking where a project goes, and your GitHub account…")
                                    (_ ": asking which projects and agents there are…"))))
    (vikix-office--request
     '("office" "--form") 'vikix-office--action
     (lambda (output error)
       (if error (vikix-office--notice error)
         (condition-case err
             (vikix-office--form-draw
              owner desk
              (json-parse-string output :object-type 'alist :array-type 'list :null-object nil :false-object :false))
           (error (vikix-office--notice (error-message-string err)))))))))
;; Bound at every load, as the Office's map is (see vikix-office--bind-keys).
(defvar vikix-office-form-map (make-sparse-keymap))
(set-keymap-parent vikix-office-form-map widget-keymap)
(define-key vikix-office-form-map (kbd "C-c C-c") #'vikix-office-form-submit)
(define-key vikix-office-form-map (kbd "C-c C-k") #'vikix-office-form-cancel)
(defun vikix-office-new-task ()
  "Make a task: a record of its own, ready, at a desk that stands or with
the topic of the desk to make, queued when you say so: a form. Nothing
is started by it: the scheduler starts the queue's next on your word."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (vikix-office--form-open 'task)))
(defun vikix-office--form-draw-task (owner offer)
  "The New task form: the words, a desk that stands (nobody at it) or the
project and the topic of the desk to make, the priority, the tasks it
waits for, the worker's choices as the desk form has them, and whether it
is queued at once (unticked: nothing picked by guessing). With what the
backend OFFERed (the projects, the agents), in OWNER's desk pane."
  (let* ((buffer (generate-new-buffer "*Office new task*"))
         (window (with-current-buffer owner
                   (and (buffer-live-p vikix-office--detail)
                        (get-buffer-window vikix-office--detail vikix-office--frame))))
         (agents (alist-get 'agents offer)) (projects (alist-get 'projects offer))
         (desks (with-current-buffer owner
                  (cl-remove-if-not (lambda (r) (and (vikix-office--worker-p r) (not (alist-get 'agents r))))
                                    (alist-get 'desks vikix-office--data))))
         widgets)
    (with-current-buffer buffer
      (kill-all-local-variables)
      (let ((inhibit-read-only t)) (erase-buffer))
      (remove-overlays)
      (widget-insert (propertize "New task" 'face '(:inherit variable-pitch :height 1.3 :weight bold)) "\n")
      (widget-insert "A task of its own, with an id for life (vikix agents tasks): ready at a desk that stands, or with the topic of the desk the scheduler makes for it; queued when the box is ticked. Nothing starts a worker but you: Start next (S), or auto=on in ~/.config/vikix/office.\n\n")
      (push (cons 'task (widget-create 'text :format "Task:\n%v\n" :help-echo "The task, in your words: the worker's first prompt" ""))
            widgets)
      (widget-insert (propertize "         in your words\n" 'face 'shadow))
      (widget-insert "\n")
      ;; A desk that stands is one choice; a desk to make is the project and a topic.
      (push (cons 'desk
                  (apply #'widget-create 'menu-choice :tag "Desk" :value ""
                         :format "%t:     %[%v%]\n" :button-prefix "[" :button-suffix "]"
                         :help-echo "A desk that stands with nobody at it, or none: the project and topic below name the desk to make"
                         '(item :tag "none: a desk to make, from the project and topic below" :format "%t" :value "")
                         (mapcar (lambda (r)
                                   (list 'item :tag (concat (vikix-office--one-line (alist-get 'title r)) "  "
                                                            (abbreviate-file-name (alist-get 'worktree (alist-get 'desk r))))
                                         :format "%t" :value (alist-get 'worktree (alist-get 'desk r))))
                                 desks)))
            widgets)
      (widget-insert (propertize "         a desk that stands, nobody at it; its project is the task's\n" 'face 'shadow))
      (push (cons 'project
                  (apply #'widget-create 'menu-choice :tag "Project" :value ""
                         :format "%t:  %[%v%]\n" :button-prefix "[" :button-suffix "]"
                         :help-echo "The project, for a desk to make (vikix project list): a click or RET opens the list"
                         '(item :tag "pick one" :format "%t" :value "")
                         (mapcar (lambda (p)
                                   (list 'item :tag (concat (alist-get 'name p) "  " (or (alist-get 'short p) "")
                                                            (if (eq (alist-get 'repo p) t) "" "  (no repository: its own folder, no topic)"))
                                         :format "%t" :value (alist-get 'name p)))
                                 projects)))
            widgets)
      (push (cons 'topic (widget-create 'editable-field :size 40 :format "Topic:    %v\n"
                                        :help-echo "A word or two for the work: the desk to make, its folder's ending and its branch" ""))
            widgets)
      (widget-insert (propertize "         for a desk to make: a word or two (wifi-fix); needed for a repository\n" 'face 'shadow))
      (widget-insert "\n")
      (push (cons 'priority
                  (apply #'widget-create 'radio-button-choice :tag "Priority" :value "normal"
                         :format "Priority: %v"
                         :help-echo "critical and high go before normal in the queue; low after"
                         (mapcar (lambda (p) (list 'item :tag p :format "%t  " :value p)) '("critical" "high" "normal" "low"))))
            widgets)
      (widget-insert "\n")
      (push (cons 'after (widget-create 'editable-field :size 40 :format "After:    %v\n"
                                        :help-echo "Task ids this one waits for (t-20261014-0d2c16), commas between" ""))
            widgets)
      (widget-insert (propertize "         the tasks it waits for, by id, commas between; empty for none\n" 'face 'shadow))
      (widget-insert "\n")
      (push (cons 'agent
                  (apply #'widget-create 'menu-choice :tag "Agent"
                         :value "" :format "%t: %[%v%]\n" :button-prefix "[" :button-suffix "]"
                         :help-echo "Which agent works it: yours, or another (vikix agent --list)"
                         (list 'item :tag (concat "yours (" (or (alist-get 'default offer) "claude") ")") :format "%t" :value "")
                         (mapcar (lambda (a)
                                   (list 'item
                                         :tag (concat (alist-get 'name a) "  " (or (alist-get 'about a) "")
                                                      (cond ((eq (alist-get 'yours a) t) "  (yours)")
                                                            ((eq (alist-get 'installed a) t) "")
                                                            (t "  (not installed yet)")))
                                         :format "%t" :value (alist-get 'name a)))
                                 agents)))
            widgets)
      (widget-insert "\n")
      (push (cons 'local (widget-create 'checkbox nil)) widgets)
      (widget-insert " On a model on this laptop (Ollama), offline\n")
      (push (cons 'push (widget-create 'checkbox nil)) widgets)
      (widget-insert " May push as you: your SSH agent goes with it\n")
      (push (cons 'notests (widget-create 'checkbox nil)) widgets)
      (widget-insert " No tests by themselves when it hands in (the Test button runs them still)\n\n")
      (let ((default (or (alist-get 'mode offer) "autonomous")))
        (push (cons 'mode
                    (apply #'widget-create 'radio-button-choice :tag "Mode" :value default
                           :format "Mode (Codex): how free the worker is; the house default is %v"
                           (mapcar (lambda (m) (list 'item :tag m :format "%t\n" :value m))
                                   (or (alist-get 'modes offer) '("supervised" "autonomous" "unrestricted")))))
              widgets))
      (widget-insert "\n")
      (push (cons 'queue (widget-create 'checkbox nil)) widgets)
      (widget-insert " Queue it: into the queue at once, for the scheduler to start on your word (unticked: ready, Q queues it later)\n\n")
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-submit)) "Make task")
      (widget-insert "  ")
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-cancel)) "Cancel")
      (widget-insert "\n\n"
                     (propertize "A click or RET on a [choice] opens its list; TAB moves between the fields; C-c C-c is the button, C-c C-k cancels."
                                 'face 'shadow))
      (use-local-map vikix-office-form-map)
      (widget-setup)
      (setq vikix-office--form (list :owner owner :desk 'task :offer offer :widgets widgets :window window))
      (goto-char (point-min))
      (widget-forward 1))
    (if (window-live-p window)
        (progn (set-window-buffer window buffer) (select-window window))
      (pop-to-buffer buffer))
    buffer))
(defun vikix-office--form-task-args ()
  "The backend's words for the New task form as it stands; a user error for what is missing."
  (let* ((form vikix-office--form)
         (text (string-trim (or (vikix-office--form-value 'task) "")))
         (desk (vikix-office--form-value 'desk))
         (project (vikix-office--form-value 'project))
         (topic (string-trim (or (vikix-office--form-value 'topic) "")))
         (priority (or (vikix-office--form-value 'priority) "normal"))
         (after (split-string (or (vikix-office--form-value 'after) "") "[, ]+" t))
         (agent (vikix-office--form-value 'agent))
         (mode (vikix-office--form-value 'mode))
         (offered (cl-find project (alist-get 'projects (plist-get form :offer))
                           :key (lambda (p) (alist-get 'name p)) :test #'equal))
         (at-desk (not (member desk '(nil "")))))
    (when (string-empty-p text)
      (vikix-office--form-say "The task needs words")
      (user-error "The task needs words"))
    (when (and (not at-desk) (member project '(nil "")))
      (vikix-office--form-say "Pick a desk that stands, or the project of the desk to make: a click or RET on [pick one] opens the list")
      (user-error "Pick a desk, or the project"))
    (when (and (not at-desk) (eq (alist-get 'repo offered) t) (string-empty-p topic))
      (vikix-office--form-say "A repository's desk needs a topic: a word or two for the work")
      (user-error "A repository's desk needs a topic"))
    (dolist (id after)
      (unless (string-match-p "\\`t-[0-9]\\{8\\}-[0-9a-f]\\{6\\}\\'" id)
        (vikix-office--form-say (concat "After takes task ids (t-20261014-0d2c16), not " id))
        (user-error "After takes task ids")))
    (append (list "office" "--new-task" (if at-desk "-" project) text)
            (if at-desk (list "--desk" desk) (unless (string-empty-p topic) (list "--topic" topic)))
            (unless (equal priority "normal") (list "--priority" priority))
            (apply #'append (mapcar (lambda (id) (list "--after" id)) after))
            (unless (member agent '(nil "")) (list "--use" agent))
            (and (vikix-office--form-value 'local) '("--local"))
            (and (vikix-office--form-value 'push) '("--push"))
            (and (vikix-office--form-value 'notests) '("--no-tests"))
            (and mode (not (equal mode (or (alist-get 'mode (plist-get form :offer)) "autonomous")))
                 (list "--mode" mode))
            (and (vikix-office--form-value 'queue) '("--queue")))))

(defun vikix-office--form-draw (owner desk offer)
  "Draw the form for DESK (nil: a new desk; `plan': a plan; `project': a project) with what the backend OFFERed, in OWNER's desk pane."
  (pcase desk
    ('plan (vikix-office--form-draw-plan owner offer))
    ('project (vikix-office--form-draw-project owner offer))
    ('task (vikix-office--form-draw-task owner offer))
    (_ (vikix-office--form-draw-desk owner desk offer))))
(defun vikix-office--form-place (owner buffer)
  "Put the form BUFFER in OWNER's desk pane window, else another; that window, for the way back."
  (let ((window (with-current-buffer owner (vikix-office--pane-window))))
    (if (window-live-p window)
        (progn (set-window-buffer window buffer) (select-window window))
      (pop-to-buffer buffer))
    window))
(defun vikix-office--form-plan-task-from (task)
  "A template's TASK (the backend's, as read_plan reads it) as the form's
values: a line of the template beginning EDIT: is the field's hint, the
field itself empty, since those words are yours to write; any other words
are the field's, to edit."
  (let* ((text (or (alist-get 'text task) ""))
         (release (or (alist-get 'release task) ""))
         (edit (lambda (s) (and (string-prefix-p "EDIT:" s) (string-trim (substring s 5))))))
    (list (cons 'name (or (alist-get 'name task) ""))
          (cons 'desk (or (alist-get 'desk task) ""))
          (cons 'after (mapconcat #'identity (alist-get 'after task) ", "))
          (cons 'task (if (funcall edit text) "" text))
          (cons 'hint (funcall edit text))
          (cons 'release (if (funcall edit release) "" release))
          (cons 'release-hint (funcall edit release))
          (cons 'acceptance (mapconcat #'identity (alist-get 'acceptance task) "\n"))
          (cons 'agent (or (alist-get 'agent task) ""))
          (cons 'local (eq (alist-get 'local task) t))
          (cons 'push (eq (alist-get 'push task) t))
          (cons 'notests (eq (alist-get 'no_tests task) t))
          (cons 'mode (or (alist-get 'mode task) "")))))
(defun vikix-office--form-plan-template-tasks (offer template)
  "The tasks of TEMPLATE among what the backend OFFERed, as the form's values."
  (let ((tp (cl-find template (alist-get 'templates offer) :key (lambda (x) (alist-get 'name x)) :test #'equal)))
    (mapcar #'vikix-office--form-plan-task-from (alist-get 'tasks tp))))
(defun vikix-office--form-plan-empty-task ()
  "A task added by hand: nothing filled in."
  (vikix-office--form-plan-task-from '((name . "") (desk . "") (text . "EDIT: the worker's job, in your words") (release . ""))))
(defun vikix-office--form-note (width text &optional indent)
  "TEXT in the shade under a field, INDENT columns in (eight), its lines
broken to fit the box (WIDTH inside), a newline in it a new line."
  (let ((indent (or indent 8)))
    (dolist (part (split-string text "\n"))
      (dolist (line (vikix-office--fill part (- width indent 2)))
        (widget-insert (propertize (concat (make-string indent ?\s) line "\n") 'face 'shadow))))))
(defun vikix-office--form-hint (hint)
  "A template's HINT for a field, its example (after \"E.g.\") on a line of its own."
  (replace-regexp-in-string " E\\.g\\. " "\n        e.g. " hint))
(defun vikix-office--form-plan-state ()
  "The New plan form's values as they stand, for a redraw to put back:
a plist of the fields, and :tasks the tasks' values, a list of alists."
  (let ((tasks (plist-get vikix-office--form :tasks)))
    (list :template (vikix-office--form-value 'template)
          :project (vikix-office--form-value 'project)
          :name (vikix-office--form-value 'name)
          :at-once (vikix-office--form-value 'at-once)
          :gate (vikix-office--form-value 'gate)
          :tasks (mapcar (lambda (tw)
                           (mapcar (lambda (cell)
                                     (cons (car cell) (if (widgetp (cdr cell)) (widget-value (cdr cell)) (cdr cell))))
                                   tw))
                         tasks))))
(defun vikix-office--form-plan-redraw (state focus)
  "Draw this form again with STATE's values; point goes to FOCUS (a task's
index and a field's name, as (1 . task)) when it is there."
  (vikix-office--form-draw-plan (plist-get vikix-office--form :owner) (plist-get vikix-office--form :offer)
                                state (current-buffer) focus))
(defun vikix-office--form-draw-plan (owner offer &optional state buffer focus)
  "The New plan form: a template, the project, the plan's name, the two
settings every template has, and the template's tasks as fields, each with
the words the template asks for as its hint; Add a task and Remove reshape
it. What the backend OFFERed names them. STATE, the form's values as
`vikix-office--form-plan-state' gives them, is what a redraw (a template
picked, a task added or removed) puts back, into BUFFER, the form's; else a
new buffer is made and placed. FOCUS names where point goes on a redraw."
  (let* ((fresh (null buffer))
         (buffer (or buffer (generate-new-buffer "*Office new plan*")))
         (templates (alist-get 'templates offer))
         (projects (cl-remove-if-not (lambda (p) (eq (alist-get 'repo p) t)) (alist-get 'projects offer)))
         (agents (alist-get 'agents offer))
         (folder (or (alist-get 'plans_folder offer) "~/.config/vikix/plans"))
         (tasks (plist-get state :tasks))
         (window (plist-get vikix-office--form :window))
         ;; The width of the window the form is in, or will be placed in
         ;; (the owner's desk pane), as the Office's boxes measure it.
         (geometry (vikix-office--geometry
                    (let ((w (or (and (not fresh) (get-buffer-window buffer t))
                                 (with-current-buffer owner (vikix-office--pane-window)))))
                      (and (window-live-p w) w))))
         (width (car geometry)) (chars (cdr geometry))
         widgets task-widgets at)
    (with-current-buffer buffer
      (kill-all-local-variables)
      (let ((inhibit-read-only t)) (erase-buffer))
      (remove-overlays)
      (setq vikix-office--live (cons width (propertize (string (aref chars 5)) 'face 'shadow)))
      (face-remap-add-relative 'widget-field '(:extend nil))
      (widget-insert (propertize "New plan" 'face '(:inherit variable-pitch :height 1.3 :weight bold)) "\n")
      (widget-insert "A plan is tasks in order, each one worker's job at a desk, run for you (vikix agents plan). "
                     "Pick a template and its tasks come up below, each with what it asks you to write; "
                     "Write plan writes the file, with your words in, and the Plans box has its Run.\n\n")
      ;; The plan's own settings in a box like the tasks' (Vid, 2026-10-12), a
      ;; rule between: the template, the project, the name, how it runs.
      (vikix-office--live-box width chars "Plan" (lambda ()
      ;; A choice that makes something starts unpicked (Vid, 2026-10-10).
      (push (cons 'template
                  (apply #'widget-create 'menu-choice :tag "Template" :value (or (plist-get state :template) "")
                         :format "  %t: %[%v%]\n" :button-prefix "[" :button-suffix "]"
                         :help-echo "The plan's shape (vikix agents plan templates): a click or RET opens the list"
                         ;; Picked, the form is drawn again with that template's tasks; the rest stays as typed.
                         :notify (lambda (w &rest _)
                                   (let ((state (vikix-office--form-plan-state)))
                                     (vikix-office--form-plan-redraw
                                      (plist-put state :tasks (vikix-office--form-plan-template-tasks
                                                               (plist-get vikix-office--form :offer) (widget-value w)))
                                      '(0 . task))))
                         '(item :tag "pick one" :format "%t" :value "")
                         (mapcar (lambda (tp)
                                   (list 'item :tag (concat (alist-get 'name tp) "  " (or (alist-get 'about tp) "")
                                                            (if (eq (alist-get 'yours tp) t) "  (yours)" ""))
                                         :format "%t" :value (alist-get 'name tp)))
                                 templates)))
            widgets)
      (vikix-office--form-note width (concat "Vikix's, and your own from " (abbreviate-file-name folder) "/templates/") 12)
      (vikix-office--live-rule width chars)
      (push (cons 'project
                  (apply #'widget-create 'menu-choice :tag "Project" :value (or (plist-get state :project) "")
                         :format "  %t:  %[%v%]\n" :button-prefix "[" :button-suffix "]"
                         :help-echo "The project the plan is for: a repository, since its desks are worktrees"
                         '(item :tag "pick one" :format "%t" :value "")
                         (mapcar (lambda (p)
                                   (list 'item :tag (concat (alist-get 'name p) "  " (or (alist-get 'short p) ""))
                                         :format "%t" :value (alist-get 'name p)))
                                 projects)))
            widgets)
      (vikix-office--form-note width "a repository: a plan's desks are worktrees of it" 12)
      (vikix-office--live-rule width chars)
      (push (cons 'name (widget-create 'editable-field :size 30 :format "  Name:     %v\n"
                                       :help-echo "A word for the plan: its file's name, and its desks'"
                                       (or (plist-get state :name) "")))
            widgets)
      (vikix-office--form-note width (concat "a word (letters, digits, dashes): " (abbreviate-file-name folder)
                                             "/NAME.toml; \"topic\" in a desk's name becomes it")
                               12)
      (vikix-office--live-rule width chars)
      (push (cons 'at-once (widget-create 'editable-field :size 4 :format "  At once:  %v  workers running together, at most (empty: the template's)\n"
                                          :help-echo "How many workers run together, at most" (or (plist-get state :at-once) "")))
            widgets)
      (push (cons 'gate
                  (widget-create 'menu-choice :tag "Gate" :value (or (plist-get state :gate) "")
                                 :format "  %t:     %[%v%]\n" :button-prefix "[" :button-suffix "]"
                                 :help-echo "Whether a desk's release waits for your yes"
                                 '(item :tag "the template's" :format "%t" :value "")
                                 '(item :tag "me: a desk's release waits for your yes" :format "%t" :value "me")
                                 '(item :tag "none: a desk is released as its chain ends" :format "%t" :value "none")))
            widgets)))
      (widget-insert "\n")
      ;; The tasks: the template's, each a worker's job, as fields; a line the
      ;; template asks you to write (EDIT:) is a hint under an empty field.
      ;; Each task is a box of its own (2026-10-11: as prose, the tasks ran
      ;; into one another), closed on the right by vikix-office--live-sides
      ;; after each change since its fields grow, with a rule between its
      ;; parts: who and where, the words, the release, the acceptance, the
      ;; agent and its switches. A field's grey stops at the side: the face
      ;; doesn't extend past the line's end here.
      (when tasks
        (widget-insert (propertize "Tasks" 'face 'bold)
                       (propertize "  the template's, in order; tasks at one desk are a chain, at different desks they run side by side\n" 'face 'shadow))
        (let ((i 0))
          (dolist (task tasks)
            (let ((n i) tw)
              (widget-insert "\n")
              (vikix-office--live-box width chars (format "Task %d" (1+ n)) (lambda ()
              (push (cons 'name (widget-create 'editable-field :size 16 :format "  Name:  %v"
                                               :help-echo "A word: what after names" (alist-get 'name task)))
                    tw)
              (push (cons 'desk (widget-create 'editable-field :size 16 :format "   Desk: %v"
                                               :help-echo "The desk it works at: the worktree's ending and the branch; topic becomes the plan's name"
                                               (alist-get 'desk task)))
                    tw)
              (push (cons 'after (widget-create 'editable-field :size 20 :format "   After: %v\n"
                                                :help-echo "The tasks it waits for, by name, with commas" (alist-get 'after task)))
                    tw)
              (vikix-office--live-rule width chars)
              ;; A text field ends in a newline of its own: no "\n" after %v.
              (push (cons 'task (widget-create 'text :format "  Task:\n%v"
                                               :help-echo "The worker's job, in your words: its first prompt" (alist-get 'task task)))
                    tw)
              (when (equal (cons n 'task) focus) (setq at (cdr (car tw))))
              (when (alist-get 'hint task)
                (vikix-office--form-note width (concat (vikix-office--form-hint (alist-get 'hint task))
                                                       "\n(left empty, that line stays in the file as EDIT: for you to write there)")))
              (vikix-office--live-rule width chars)
              (push (cons 'release (widget-create 'editable-field :size 60 :format "  Release: %v\n"
                                                  :help-echo "One line, what the release brings: what its commit and tag say after the version"
                                                  (alist-get 'release task)))
                    tw)
              (vikix-office--form-note width "one line, what the release brings: the release's commit says it after the version (Vikix 0.72.44: that line); for the last task at a desk")
              (when (alist-get 'release-hint task)
                (vikix-office--form-note width (concat (vikix-office--form-hint (alist-get 'release-hint task)) " (left empty, it stays as EDIT:)")))
              (vikix-office--live-rule width chars)
              (push (cons 'acceptance (widget-create 'text :format "  Acceptance, a line each (what the work is judged by):\n%v"
                                                     :help-echo "The criteria the work is judged by, a line each; empty for none"
                                                     (alist-get 'acceptance task)))
                    tw)
              (vikix-office--live-rule width chars)
              (push (cons 'agent
                          (apply #'widget-create 'menu-choice :tag "  Agent" :value (alist-get 'agent task)
                                 :format "%t: %[%v%]" :button-prefix "[" :button-suffix "]"
                                 :help-echo "Which agent works the task: yours, or another"
                                 (list 'item :tag (concat "yours (" (or (alist-get 'default offer) "claude") ")") :format "%t" :value "")
                                 (mapcar (lambda (a) (list 'item :tag (alist-get 'name a) :format "%t" :value (alist-get 'name a))) agents)))
                    tw)
              (widget-insert "   ")
              (push (cons 'local (widget-create 'checkbox (alist-get 'local task))) tw)
              (widget-insert " local model  ")
              (push (cons 'push (widget-create 'checkbox (alist-get 'push task))) tw)
              (widget-insert " may push  ")
              (push (cons 'notests (widget-create 'checkbox (alist-get 'notests task))) tw)
              (widget-insert " no tests   ")
              (push (cons 'mode
                          (apply #'widget-create 'menu-choice :tag "Mode" :value (alist-get 'mode task)
                                 :format "%t: %[%v%]\n" :button-prefix "[" :button-suffix "]"
                                 :help-echo "How free the worker is (Codex's): the house default, supervised, autonomous or unrestricted"
                                 '(item :tag "the house default" :format "%t" :value "")
                                 (mapcar (lambda (m) (list 'item :tag m :format "%t" :value m))
                                         (or (alist-get 'modes offer) '("supervised" "autonomous" "unrestricted")))))
                    tw)
              (push (cons 'hint (alist-get 'hint task)) tw)
              (push (cons 'release-hint (alist-get 'release-hint task)) tw)
              (widget-insert "  ")
              (widget-create 'push-button
                             :notify (lambda (&rest _)
                                       (let ((state (vikix-office--form-plan-state)))
                                         (vikix-office--form-plan-redraw
                                          (plist-put state :tasks (append (seq-take (plist-get state :tasks) n)
                                                                          (seq-drop (plist-get state :tasks) (1+ n))))
                                          '(-1 . none))))
                             "Remove this task")
              (widget-insert "\n")))
              (push (nreverse tw) task-widgets)
              (setq i (1+ i)))))
        (widget-insert "\n")
        (widget-create 'push-button
                       :notify (lambda (&rest _)
                                 (let* ((state (vikix-office--form-plan-state))
                                        (n (length (plist-get state :tasks))))
                                   (vikix-office--form-plan-redraw
                                    (plist-put state :tasks (append (plist-get state :tasks) (list (vikix-office--form-plan-empty-task))))
                                    (cons n 'name))))
                       "Add a task")
        (widget-insert "\n"))
      (widget-insert "\n")
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-submit)) "Write plan")
      (widget-insert "  ")
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-cancel)) "Cancel")
      (widget-insert "\n\n"
                     (propertize "A click or RET on a [choice] opens its list; TAB moves between the fields; C-c C-c is the button, C-c C-k cancels. Nothing runs until you press Run in the Plans box."
                                 'face 'shadow))
      (use-local-map vikix-office-form-map)
      (widget-setup)
      (vikix-office--live-sides)
      (add-hook 'after-change-functions #'vikix-office--live-sides nil t)
      (add-hook 'post-command-hook #'vikix-office--live-sides nil t)
      (setq vikix-office--form (list :owner owner :desk 'plan :offer offer :widgets widgets
                                     :tasks (nreverse task-widgets) :window window))
      (when (and (null at) focus (>= (car focus) 0))
        (setq at (alist-get (cdr focus) (nth (car focus) (plist-get vikix-office--form :tasks)))))
      (if (widgetp at)
          (goto-char (widget-field-start at))
        (goto-char (point-min))
        (widget-forward 1)))
    (when fresh
      (let ((window (vikix-office--form-place owner buffer)))
        (with-current-buffer buffer (setq vikix-office--form (plist-put vikix-office--form :window window)))))
    buffer))
(defun vikix-office--form-draw-desk (owner desk offer)
  "Draw the form for DESK (nil: a new desk) with what the backend OFFERed, in OWNER's desk pane."
  (let* ((buffer (generate-new-buffer (if desk "*Office worker*" "*Office new desk*")))
         (window (with-current-buffer owner
                   (and (buffer-live-p vikix-office--detail)
                        (get-buffer-window vikix-office--detail vikix-office--frame))))
         (agents (alist-get 'agents offer)) (projects (alist-get 'projects offer))
         widgets)
    (with-current-buffer buffer
      (kill-all-local-variables)
      (let ((inhibit-read-only t)) (erase-buffer))
      (remove-overlays)
      (widget-insert (propertize (if desk (concat "Worker at " (vikix-office--one-line (alist-get 'title desk))) "New desk")
                                 'face '(:inherit variable-pitch :height 1.3 :weight bold))
                     "\n")
      (widget-insert (if desk
                         "An agent on a task at this desk, on a workspace to itself. The task is its first prompt and goes into the desk's record; the task before it goes into the desk's history. Nothing typed is a session: an agent to talk with.\n\n"
                       "A worktree of the project beside it, on a branch named by the topic, and a record. With a task, a worker is started at it; without, the desk alone, for a worker later.\n\n"))
      (unless desk
        ;; The project is always picked, never guessed from the desk selected
        ;; (Vid, 2026-10-10): a desk in the wrong project is a worktree to undo.
        (push (cons 'project
                    (apply #'widget-create 'menu-choice :tag "Project" :value ""
                           :format "%t: %[%v%]\n" :button-prefix "[" :button-suffix "]"
                           :help-echo "The project the desk is for (vikix project list): a click or RET opens the list"
                           '(item :tag "pick one" :format "%t" :value "")
                           (mapcar (lambda (p)
                                     (list 'item :tag (concat (alist-get 'name p) "  " (or (alist-get 'short p) "")
                                                              (if (eq (alist-get 'repo p) t) "" "  (no repository: its own folder, no topic)"))
                                           :format "%t" :value (alist-get 'name p)))
                                   projects)))
              widgets)
        (widget-insert "\n")
        (push (cons 'topic (widget-create 'editable-field :size 40 :format "Topic:   %v\n"
                                          :help-echo "A word or two for the work: the worktree's ending and the branch" ""))
              widgets)
        (widget-insert (propertize "         a word or two for the work (wifi-fix, chapter-3): the folder's ending and the branch; needed for a repository\n" 'face 'shadow)))
      (widget-insert "\n")
      (push (cons 'task (widget-create 'text :format "Task:\n%v\n" :help-echo "The worker's task, in your words: its first prompt" ""))
            widgets)
      (widget-insert (propertize (if desk "         in your words; nothing for a session, the record left as it is\n"
                                   "         in your words; nothing for the desk alone\n")
                                 'face 'shadow))
      (widget-insert "\n")
      (push (cons 'agent
                  (apply #'widget-create 'menu-choice :tag "Agent"
                         :value "" :format "%t: %[%v%]\n" :button-prefix "[" :button-suffix "]"
                         :help-echo "Which agent: yours, or another (vikix agent --list): a click or RET opens the list"
                         (list 'item :tag (concat "yours (" (or (alist-get 'default offer) "claude") ")") :format "%t" :value "")
                         (mapcar (lambda (a)
                                   (list 'item
                                         :tag (concat (alist-get 'name a) "  " (or (alist-get 'about a) "")
                                                      (cond ((eq (alist-get 'yours a) t) "  (yours)")
                                                            ((eq (alist-get 'installed a) t) "")
                                                            (t "  (not installed yet: its installer is offered in the terminal)")))
                                         :format "%t" :value (alist-get 'name a)))
                                 agents)))
            widgets)
      (widget-insert "\n")
      (push (cons 'local (widget-create 'checkbox nil)) widgets)
      (widget-insert (concat " On a model on this laptop (Ollama), offline: "
                             (let ((names (mapcar (lambda (a) (alist-get 'name a))
                                                  (cl-remove-if-not (lambda (a) (eq (alist-get 'local a) t)) agents))))
                               (if names (concat (mapconcat #'identity names ", ") " can") "none installed can"))
                             "\n"))
      (push (cons 'push (widget-create 'checkbox nil)) widgets)
      (widget-insert " May push as you: your SSH agent goes with it, so git push works at the desk (no: it commits, you push)\n")
      (push (cons 'notests (widget-create 'checkbox nil)) widgets)
      (widget-insert " No tests by themselves when it hands in (the Test button runs them still)\n\n")
      ;; The mode: Codex's for now (another agent with one picked is refused by the backend, with the words).
      (let ((default (or (alist-get 'mode offer) "autonomous")))
        (push (cons 'mode
                    (apply #'widget-create 'radio-button-choice :tag "Mode" :value default
                           :format "Mode (Codex): how free the worker is; the house default is %v"
                           :help-echo "supervised: its sandbox is the desk, every step out of it asks you; autonomous: a reviewer of Codex's own answers them; unrestricted: no sandbox, no approvals"
                           (mapcar (lambda (m)
                                     (list 'item :tag (concat m "  "
                                                              (pcase m
                                                                ("supervised" "its sandbox is the desk alone; every step out of it (a commit, the tests) asks you unless Vikix's rules allow it")
                                                                ("autonomous" "the same sandbox; a reviewer of Codex's own answers those steps, the network on")
                                                                ("unrestricted" "NO SANDBOX, NO APPROVALS: for a VM or a container; refused in a project's own folder, warned about, recorded")
                                                                (_ "")))
                                           :format "%t\n" :value m))
                                   (or (alist-get 'modes offer) '("supervised" "autonomous" "unrestricted")))))
              widgets))
      (widget-insert "\n")
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-submit))
                     (if desk "Start worker" "Make desk"))
      (widget-insert "  ")
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-cancel)) "Cancel")
      (widget-insert "\n\n"
                     (propertize (concat "A click or RET on a [choice] opens its list; TAB moves between the fields; C-c C-c is the button, C-c C-k cancels."
                                         (if (eq (alist-get 'display offer) :false)
                                             " No display here: a worker's terminal can't open from this Office; a desk alone can be made."
                                           ""))
                                 'face 'shadow))
      (use-local-map vikix-office-form-map)
      (widget-setup)
      (setq vikix-office--form (list :owner owner :desk desk :offer offer :widgets widgets :window window))
      (goto-char (point-min))
      (widget-forward 1))
    (if (window-live-p window)
        (progn (set-window-buffer window buffer) (select-window window))
      (pop-to-buffer buffer))
    buffer))
(defconst vikix-office--project-wheres
  '(("public" "GitHub, public" "on GitHub for anyone to see, pushed once; origin set")
    ("private" "GitHub, private" "on GitHub for you alone, pushed once; origin set")
    ("local" "Here, a repository" "a git repository under the root alone, nothing on GitHub (push later, when you want)")
    ("folder" "A folder" "a folder with a log, no git"))
  "The New project form's Where: the backend's word, the label, what it means.")
(defun vikix-office--form-draw-project (owner offer)
  "The New project form: a name, where it goes (GitHub public or private,
a repository here, a folder), its title, description and first step, and
the log kept apart; with what the backend OFFERed (the root, the logs
folder, the GitHub account), in OWNER's desk pane."
  (let* ((buffer (generate-new-buffer "*Office new project*"))
         (window (with-current-buffer owner
                   (and (buffer-live-p vikix-office--detail)
                        (get-buffer-window vikix-office--detail vikix-office--frame))))
         (root (abbreviate-file-name (or (alist-get 'root offer) "~/src")))
         (logs (abbreviate-file-name (or (alist-get 'logs offer) "~/src/project-logs")))
         (github (alist-get 'github offer))
         widgets)
    (with-current-buffer buffer
      (kill-all-local-variables)
      (let ((inhibit-read-only t)) (erase-buffer))
      (remove-overlays)
      (widget-insert (propertize "New project" 'face '(:inherit variable-pitch :height 1.3 :weight bold)) "\n")
      (widget-insert "A folder under " root " with a log, which vikix project lists (vikix project new); as a repository, with a README and a first commit; on GitHub, made there and pushed once through gh's login. Then a desk at it: New desk.\n\n")
      (push (cons 'name (widget-create 'editable-field :size 30 :format "Name:         %v\n"
                                       :help-echo "A word: the folder's name under the root, and the repository's" ""))
            widgets)
      (widget-insert (propertize (concat "              a word (letters, digits, dots, dashes): " root "/NAME, and the repository's name\n") 'face 'shadow))
      (widget-insert "\n")
      ;; Where it goes is always picked (Vid, 2026-10-10: a choice that makes something starts unpicked).
      (push (cons 'where
                  (apply #'widget-create 'menu-choice :tag "Where" :value ""
                         :format "%t:        %[%v%]\n" :button-prefix "[" :button-suffix "]"
                         :help-echo "On GitHub, public or private; a repository here; or a folder with a log: a click or RET opens the list"
                         '(item :tag "pick one" :format "%t" :value "")
                         (mapcar (lambda (w) (list 'item :tag (concat (nth 1 w) "  " (nth 2 w)) :format "%t" :value (car w)))
                                 vikix-office--project-wheres)))
            widgets)
      (widget-insert (propertize (concat "              "
                                         (cond ((stringp github) (concat "GitHub: signed in as " github " (gh), so the repository is github.com/" github "/NAME"))
                                               ((eq (alist-get 'gh offer) t) "GitHub can't be asked: gh isn't signed in (gh auth login in a terminal), or GitHub is out of reach; the two GitHub choices are refused until it can")
                                               (t "GitHub is out of reach: gh (the package github-cli) isn't installed; the two GitHub choices are refused until it is"))
                                         "\n")
                                 'face 'shadow))
      (widget-insert "\n")
      (push (cons 'title (widget-create 'editable-field :size 50 :format "Title:        %v\n"
                                        :help-echo "The log's heading and the README's; empty: from the name" ""))
            widgets)
      (widget-insert (propertize "              the log's heading and the README's (empty: the name, as words)\n" 'face 'shadow))
      (push (cons 'description (widget-create 'editable-field :size 50 :format "Description:  %v\n"
                                              :help-echo "One line: the README's, and GitHub's About; for a repository" ""))
            widgets)
      (widget-insert (propertize "              one line: the README's second line, and GitHub's About (for a repository)\n" 'face 'shadow))
      (push (cons 'next (widget-create 'editable-field :size 50 :format "Next:         %v\n"
                                       :help-echo "The first step: the log's Next line, which the New desk form shows" ""))
            widgets)
      (widget-insert (propertize "              the first step: the log's Next line (empty: the first step)\n" 'face 'shadow))
      (widget-insert "\n")
      (push (cons 'log-apart (widget-create 'checkbox nil)) widgets)
      (widget-insert (concat " Log apart: the log in " logs "/NAME, out of the repository (for a public one whose log is yours; the log is never pushed then)\n\n"))
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-submit)) "Make project")
      (widget-insert "  ")
      (widget-create 'push-button :notify (lambda (&rest _) (vikix-office-form-cancel)) "Cancel")
      (widget-insert "\n\n"
                     (propertize "A click or RET on a [choice] opens its list; TAB moves between the fields; C-c C-c is the button, C-c C-k cancels. A push can take a while: the Office waits up to two and a half minutes."
                                 'face 'shadow))
      (use-local-map vikix-office-form-map)
      (widget-setup)
      (setq vikix-office--form (list :owner owner :desk 'project :offer offer :widgets widgets :window window))
      (goto-char (point-min))
      (widget-forward 1))
    (if (window-live-p window)
        (progn (set-window-buffer window buffer) (select-window window))
      (pop-to-buffer buffer))
    buffer))
(defun vikix-office--form-project-args ()
  "The backend's words for the New project form as it stands; a user error for what is missing."
  (let* ((offer (plist-get vikix-office--form :offer))
         (name (string-trim (or (vikix-office--form-value 'name) "")))
         (where (vikix-office--form-value 'where))
         (title (string-trim (or (vikix-office--form-value 'title) "")))
         (description (string-trim (or (vikix-office--form-value 'description) "")))
         (next (string-trim (or (vikix-office--form-value 'next) "")))
         (apart (vikix-office--form-value 'log-apart)))
    (unless (string-match-p "\\`[A-Za-z0-9][A-Za-z0-9._-]*\\'" name)
      (vikix-office--form-say "The project's name is a word: letters, digits, dots, dashes (my-book); it names the folder and the repository")
      (user-error "The project's name is a word: letters, digits, dots, dashes"))
    (when (member where '(nil ""))
      (vikix-office--form-say "Pick where it goes: a click or RET on [pick one] opens the list")
      (user-error "Pick where it goes"))
    (when (and (member where '("public" "private")) (not (stringp (alist-get 'github offer))))
      (vikix-office--form-say "GitHub can't be asked (gh not installed or not signed in: gh auth login); pick Here, a repository, and push later")
      (user-error "GitHub can't be asked: gh auth login first, or a repository here"))
    (when (and (equal where "folder") (not (string-empty-p description)))
      (vikix-office--form-say "A description goes into a README, which a folder with a log alone has not: pick a repository, or leave it empty")
      (user-error "A description is for a repository"))
    (when (and (equal where "folder") apart)
      (vikix-office--form-say "A log kept apart is for a repository: pick one, or untick Log apart")
      (user-error "A log kept apart is for a repository"))
    (append (list "office" "--project" name "--where" where)
            (unless (string-empty-p title) (list "--title" title))
            (unless (string-empty-p next) (list "--next" next))
            (unless (string-empty-p description) (list "--description" description))
            (and apart '("--log-apart")))))
(defun vikix-office--form-say (text)
  "TEXT in the form's own header line, where the eye is (the Office's is in the other pane)."
  (setq header-line-format (concat "  " (replace-regexp-in-string "%" "%%" text)))
  (force-mode-line-update))
(defun vikix-office--form-value (name)
  "The form's widget NAME's value in this buffer; nil without the widget."
  (let ((w (alist-get name (plist-get vikix-office--form :widgets))))
    (and w (widget-value w))))
(defun vikix-office--form-plan-args ()
  "The backend's words for the New plan form as it stands; a user error for what is missing."
  (let* ((template (vikix-office--form-value 'template))
         (project (vikix-office--form-value 'project))
         (name (string-trim (or (vikix-office--form-value 'name) "")))
         (at-once (string-trim (or (vikix-office--form-value 'at-once) "")))
         (gate (vikix-office--form-value 'gate)))
    (when (member template '(nil ""))
      (vikix-office--form-say "Pick the template: a click or RET on [pick one] opens the list")
      (user-error "Pick the template"))
    (when (member project '(nil ""))
      (vikix-office--form-say "Pick the project: a click or RET on [pick one] opens the list")
      (user-error "Pick the project"))
    (unless (string-match-p "\\`[a-z0-9][a-z0-9-]*\\'" name)
      (vikix-office--form-say "The plan's name is a word: letters, digits, dashes (wifi-fix); it names the file and the desks")
      (user-error "The plan's name is a word: letters, digits, dashes"))
    (unless (string-match-p "\\`[0-9]*\\'" at-once)
      (vikix-office--form-say "At once is a number of workers, or empty for the template's")
      (user-error "At once is a number of workers"))
    (append (list "office" "--plan" template name project)
            (unless (string-empty-p at-once) (list "--at-once" at-once))
            (unless (member gate '(nil "")) (list "--gate" gate))
            (and (plist-get vikix-office--form :tasks) '("--tasks")))))
(defun vikix-office--form-plan-input ()
  "The New plan form's tasks as the backend takes them on stdin: a JSON
list, a task each with its TOML keys; a user error for a task without a
name or words. Words left empty keep the template's line (EDIT:), for the
file later; a release left empty with none is no release."
  (let ((i 0) out)
    (dolist (tw (plist-get vikix-office--form :tasks))
      (setq i (1+ i))
      (let* ((value (lambda (k) (let ((w (alist-get k tw))) (if (widgetp w) (string-trim (or (widget-value w) "")) (or w "")))))
             (name (funcall value 'name)) (desk (funcall value 'desk)) (text (funcall value 'task))
             (release (funcall value 'release)) (agent (funcall value 'agent)) (mode (funcall value 'mode))
             (after (split-string (funcall value 'after) "[, ]+" t))
             (acceptance (split-string (funcall value 'acceptance) "\n" t "[ \t]+"))
             (hint (alist-get 'hint tw)) (release-hint (alist-get 'release-hint tw)))
        (unless (string-match-p "\\`[a-z0-9][a-z0-9-]*\\'" name)
          (vikix-office--form-say (format "Task %d's name is a word: letters, digits, dashes" i))
          (user-error "Task %d's name is a word: letters, digits, dashes" i))
        (when (and (string-empty-p text) (not hint))
          (vikix-office--form-say (format "Task %d (%s): the worker's job, in your words" i name))
          (user-error "Task %d (%s) has no words" i name))
        (push (append (list (cons 'name name))
                      (unless (string-empty-p desk) (list (cons 'desk desk)))
                      (when after (list (cons 'after (vconcat after))))
                      (list (cons 'task (if (string-empty-p text) (concat "EDIT: " hint) text)))
                      (cond ((not (string-empty-p release)) (list (cons 'release release)))
                            (release-hint (list (cons 'release (concat "EDIT: " release-hint)))))
                      (when acceptance (list (cons 'acceptance (vconcat acceptance))))
                      (unless (string-empty-p agent) (list (cons 'agent agent)))
                      (and (widget-value (alist-get 'local tw)) (list (cons 'local t)))
                      (and (widget-value (alist-get 'push tw)) (list (cons 'push t)))
                      (and (widget-value (alist-get 'notests tw)) (list (cons 'no-tests t)))
                      (unless (string-empty-p mode) (list (cons 'mode mode))))
              out)))
    (and out (json-serialize (vconcat (nreverse out))))))
(defun vikix-office--form-args ()
  "The backend's words for this form as it stands; a user error for what is missing."
  (unless vikix-office--form (user-error "Not a form"))
  (pcase (plist-get vikix-office--form :desk)
    ('plan (vikix-office--form-plan-args))
    ('project (vikix-office--form-project-args))
    ('task (vikix-office--form-task-args))
    (_ (vikix-office--form-desk-args))))
(defun vikix-office--form-desk-args ()
  "The desk and worker forms' words."
  (let* ((form vikix-office--form) (desk (plist-get form :desk))
         (task (string-trim (or (vikix-office--form-value 'task) "")))
         (agent (vikix-office--form-value 'agent))
         (mode (vikix-office--form-value 'mode))
         (options (append (unless (member agent '(nil "")) (list "--use" agent))
                          (and (vikix-office--form-value 'local) '("--local"))
                          (and (vikix-office--form-value 'push) '("--push"))
                          (and (vikix-office--form-value 'notests) '("--no-tests"))
                          ;; The house default is applied by the backend; only another choice is sent.
                          (and mode (not (equal mode (or (alist-get 'mode (plist-get form :offer)) "autonomous")))
                               (list "--mode" mode)))))
    (unless form (user-error "Not a form"))
    (if desk
        (append (list "office" "--worker" (alist-get 'worktree (alist-get 'desk desk)))
                (unless (string-empty-p task) (list task))
                options)
      (let* ((project (vikix-office--form-value 'project))
             (topic (string-trim (or (vikix-office--form-value 'topic) "")))
             (offered (cl-find project (alist-get 'projects (plist-get form :offer))
                               :key (lambda (p) (alist-get 'name p)) :test #'equal)))
        (when (member project '(nil ""))
          (vikix-office--form-say "Pick the project: a click or RET on [pick one] opens the list")
          (user-error "Pick the project"))
        (when (and (eq (alist-get 'repo offered) t) (string-empty-p topic))
          (vikix-office--form-say "A repository's desk needs a topic: a word or two for the work")
          (user-error "A repository's desk needs a topic: a word or two for the work"))
        (append (list "office" "--desk" project)
                (unless (string-empty-p topic) (list topic))
                (unless (string-empty-p task) (list "--task" task))
                options)))))
(defun vikix-office-form-submit ()
  "Make the desk, start the worker or write the plan, as the form says; the form closes once the backend has."
  (interactive)
  (let* ((args (vikix-office--form-args)) (owner (plist-get vikix-office--form :owner)) (buffer (current-buffer))
         (input (and (member "--tasks" args) (vikix-office--form-plan-input))))
    (unless (buffer-live-p owner) (user-error "The Office is closed"))
    (vikix-office--form-say (pcase (plist-get vikix-office--form :desk)
                              ('plan "Writing the plan…") ('project "Making the project…") ('task "Making the task…")
                              ('nil "Making the desk…") (_ "Starting the worker…")))
    (with-current-buffer owner
      (when (process-live-p vikix-office--action) (user-error "An Office action is still running"))
      ;; A project on GitHub is a push as well: the usual bound is for an answer in seconds.
      (let ((vikix-office-timeout (if (equal (nth 1 args) "--project") (max vikix-office-timeout 150) vikix-office-timeout)))
      (vikix-office--request
       args 'vikix-office--action
       (lambda (output error)
         (if error
             ;; The form stays, with what to fix said where the eye is.
             (progn (vikix-office--notice error)
                    (when (buffer-live-p buffer) (with-current-buffer buffer (vikix-office--form-say error)))
                    (message "%s" (string-trim error)))
           (let ((last (or (car (last (split-string (string-trim output) "\n" t))) "Done")))
             (when (buffer-live-p buffer) (with-current-buffer buffer (vikix-office-form-cancel)))
             ;; A plan written: the backend answers with its file alone, which
             ;; opens here for its tasks' words; the Plans box has it as a draft.
             (if (and (equal (nth 1 args) "--plan") (file-name-absolute-p last) (file-readable-p last))
                 (progn (vikix-office--notice (concat "Plan written: " (abbreviate-file-name last)
                                                      (if (and input (not (string-match-p "EDIT: " input)))
                                                          ". Run is in the Plans box."
                                                        ". Write its EDIT: lines, save; Run is in the Plans box.")))
                        (vikix-office--show-buffer (find-file-noselect last)))
               (vikix-office--notice last)))
           (vikix-office-refresh)))
       input)))))
(defun vikix-office-form-cancel ()
  "Close the form, the desk pane back in its window; nothing is started."
  (interactive)
  (let* ((form vikix-office--form) (owner (plist-get form :owner)) (window (plist-get form :window))
         (buffer (current-buffer)))
    (when (and (window-live-p window) (eq (window-buffer window) buffer) (buffer-live-p owner))
      (let ((detail (buffer-local-value 'vikix-office--detail owner)))
        (if (buffer-live-p detail) (set-window-buffer window detail) (delete-window window))))
    (kill-buffer buffer)))
(defun vikix-office--form-buffers ()
  "The form buffers open for this Office."
  (let ((owner (current-buffer)))
    (cl-remove-if-not (lambda (b) (eq (plist-get (buffer-local-value 'vikix-office--form b) :owner) owner))
                      (buffer-list))))

(defun vikix-office--cleanup ()
  (setq vikix-office--closed t)
  (dolist (b (vikix-office--form-buffers)) (kill-buffer b))
  (when (timerp vikix-office--timer) (cancel-timer vikix-office--timer))
  (setq vikix-office--timer nil)
  (when (buffer-live-p vikix-office--detail) (kill-buffer vikix-office--detail))
  (dolist (p (list vikix-office--process vikix-office--action))
    (when (processp p)
      (when-let* ((timer (process-get p 'timeout))) (cancel-timer timer))
      (when (process-live-p p) (delete-process p)))))
(defun vikix-office--frame-deleted (frame)
  (when-let* ((buffer (frame-parameter frame 'vikix-office-buffer)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (vikix-office--cleanup)
        (when (buffer-live-p vikix-office--detail) (kill-buffer vikix-office--detail)))
      (kill-buffer buffer))))
(add-hook 'delete-frame-functions #'vikix-office--frame-deleted)
(defun vikix-office-close ()
  "Leave the Office.
A frame the Office made for itself (`vikix-office-open', or the
terminal's client frame of `vikix agents office' in a terminal) is
deleted, so an emacsclient ends and the shell comes back; the only
frame there is never deleted.  Opened by hand in a frame of yours
(`vikix-office-open-here'), the frame's windows are put back as they
were."
  (interactive)
  (with-current-buffer (vikix-office--owner-buffer)
    (let ((frame vikix-office--frame) (windows vikix-office--windows))
      (vikix-office--cleanup)
      (if (and vikix-office--own-frame (frame-live-p frame) (> (length (frame-list)) 1))
          (delete-frame frame)
        (when (buffer-live-p vikix-office--detail) (kill-buffer vikix-office--detail))
        (kill-buffer (current-buffer))
        (when (and (window-configuration-p windows)
                   (frame-live-p (window-configuration-frame windows)))
          (set-window-configuration windows))))))
;; The keys are bound at every load, not inside the defvar: a defvar keeps
;; its first value, so an Office opened before an update kept the old map
;; and a key the update brought did nothing there (C, 2026-10-10). The
;; Office's own buffer uses the map itself, so a reload reaches it; the
;; desk pane's copy is made again when the Office is opened again.
(defvar vikix-office-mode-map (make-sparse-keymap))
(defun vikix-office--bind-keys (map)
  "The Office's keys in MAP, as this file has them."
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "D") #'vikix-office-answer)
    (define-key map (kbd "g") #'vikix-office-refresh)
    (define-key map (kbd "a") #'vikix-office-go)
    (define-key map (kbd "c") #'vikix-office-continue)
    (define-key map (kbd "x") #'vikix-office-close-agent)
    (define-key map (kbd "C") #'vikix-office-close-desk)
    (define-key map (kbd "P") #'vikix-office-pause)
    (define-key map (kbd "t") #'vikix-office-test)
    (define-key map (kbd "s") #'vikix-office-sort)
    (define-key map (kbd "h") #'vikix-office-history)
    (define-key map (kbd "y") #'vikix-office-accept)
    (define-key map (kbd "b") #'vikix-office-back)
    (define-key map (kbd "T") #'vikix-office-new-task)
    (dolist (n '(1 2 3 4 5))
      (define-key map (kbd (number-to-string n)) (lambda () (interactive) (vikix-office-section n))))
    (define-key map (kbd "r") #'vikix-office-review)
    (define-key map (kbd "i") #'vikix-office-tell)
    (define-key map (kbd "N") #'vikix-office-new-desk)
    (define-key map (kbd "L") #'vikix-office-new-plan)
    (define-key map (kbd "R") #'vikix-office-new-project)
    (define-key map (kbd "H") #'vikix-office-guide)
    (define-key map (kbd "w") #'vikix-office-worker)
    (define-key map (kbd "A") #'vikix-office-toggle-archive)
    (define-key map (kbd "K") #'vikix-office-toggle-parked)
    (dolist (binding '(("!" . "next") ("+" . "priority-up") ("-" . "priority-down")
                       ("M-n" . "down") ("M-p" . "up") ("d" . "defer") ("k" . "cancel")
                       ("S" . "start") ("Q" . "add")))
      (let ((action (cdr binding)))
        (define-key map (kbd (car binding)) (lambda () (interactive) (vikix-office-queue-action action)))))
    (define-key map (kbd "q") #'vikix-office-close)
    (define-key map (kbd "RET") #'vikix-office-details)
    (define-key map (kbd "TAB") #'forward-button)
    (define-key map (kbd "<backtab>") #'backward-button)
    (define-key map (kbd "n") (lambda () (interactive) (vikix-office-next 1)))
    (define-key map (kbd "p") (lambda () (interactive) (vikix-office-next -1)))
    map)
(vikix-office--bind-keys vikix-office-mode-map)
(defun vikix-office--detail-map ()
  "The desk pane's map: the Office's keys, with RET pressing a button and n and p moving a line."
  (let ((map (copy-keymap vikix-office-mode-map)))
    (define-key map (kbd "RET") #'push-button)
    (define-key map (kbd "n") #'next-line)
    (define-key map (kbd "p") #'previous-line)
    map))
(define-derived-mode vikix-office-mode special-mode "Office"
  "Tasks, handoffs and observed agent activity."
  ;; The boxes are drawn to the window's width: a line never wraps, and a
  ;; window made another width is drawn again.
  (setq-local truncate-lines t)
  (hl-line-mode 1)
  (add-hook 'window-size-change-functions #'vikix-office--resized nil t)
  (add-hook 'post-command-hook #'vikix-office--track nil t)
  (add-hook 'kill-buffer-hook #'vikix-office--cleanup nil t))
;; The two ways in share one setup: an X frame of the Office's own on the
;; desktop, or the frame the call comes from, which is a terminal's when
;; `vikix agents office' runs with no display (emacsclient -nw).
(defun vikix-office--setup (frame own &optional windows)
  "Build the Office in FRAME: the desks on the left, the one picked on the right.
OWN says the frame is the Office's, deleted by q; WINDOWS is the frame's
window configuration to put back on q otherwise.  Returns the Office buffer."
  (let ((buffer (generate-new-buffer "*The Office*"))
        (detail (generate-new-buffer "*Office desk*")))
    (set-frame-parameter frame 'vikix-office-buffer buffer)
    (with-selected-frame frame
      (switch-to-buffer buffer)
      (delete-other-windows)
      (with-current-buffer detail
        (special-mode)
        (use-local-map (vikix-office--detail-map))
        (setq-local vikix-office--owner buffer)
        (setq-local truncate-lines t)
        (add-hook 'window-size-change-functions #'vikix-office--resized nil t))
      ;; A terminal is often 80 columns: two columns of 40 would wrap every
      ;; line, so a narrow frame puts the desk below the list instead.
      (set-window-buffer (if (< (frame-width) 100)
                             (split-window-below (floor (* (window-height) 0.5)))
                           (split-window-right (floor (* (frame-width) 0.53))))
                         detail)
      (with-current-buffer buffer
        (vikix-office-mode)
        (setq vikix-office--frame frame vikix-office--detail detail
              vikix-office--own-frame own vikix-office--windows windows)
        (vikix-office--render)
        (vikix-office-refresh)
        (setq vikix-office--timer
              (run-at-time vikix-office-interval vikix-office-interval
                           (lambda () (when (buffer-live-p buffer) (with-current-buffer buffer (vikix-office-refresh))))))))
    buffer))
(defun vikix-office-open (&optional display)
  "Open the Office on X11 DISPLAY, inheriting Emacs's Vikix theme.
Interactively, the current graphical display or $DISPLAY.
Open already, the Office's frame is selected and its X window id is
returned (the outer window, the one the window manager holds), so
`vikix agents office' can ask the desktop to go to it: StumpWM takes no
notice of a frame asking for the focus from another workspace, or from
behind another window.  A frame made now returns nil: it takes the
focus as it opens."
  (interactive)
  (let ((existing (cl-find-if (lambda (f) (buffer-live-p (frame-parameter f 'vikix-office-buffer))) (frame-list))))
    (if existing
        (progn
          ;; Opened again after an update: the desk pane's copy of the keys is
          ;; made again, so the keys the update brought work there too.
          (let ((detail (buffer-local-value 'vikix-office--detail (frame-parameter existing 'vikix-office-buffer))))
            (when (buffer-live-p detail)
              (with-current-buffer detail (use-local-map (vikix-office--detail-map)))))
          (select-frame-set-input-focus existing)
          (frame-parameter existing 'outer-window-id))
      (setq display (or (and display (not (string-empty-p display)) display)
                        (and (display-graphic-p) (frame-parameter nil 'display))
                        (getenv "DISPLAY")))
      (unless (and display (not (string-empty-p display)))
        (user-error "The Office needs an X11 display; use vikix agents office --tty in a terminal"))
      (vikix-office--setup
       (make-frame `((window-system . x) (display . ,display)
                     (name . "The Office") (title . "The Office") (tool-bar-lines . 0) (menu-bar-lines . 0) (width . 150) (height . 44)))
       t)
      nil)))
(defun vikix-office-open-here (&optional own)
  "Open the Office in the selected frame, a terminal's as well as a window's.
`vikix agents office' in a terminal (no display, or --tty) runs this
through emacsclient -nw with OWN non-nil: the client's frame is the
Office's, and q deletes it, which ends the client and gives the shell
back.  Called by hand, OWN is nil and q puts the frame's windows back."
  (interactive)
  (vikix-office--setup (selected-frame) own (unless own (current-window-configuration)))
  nil)
(provide 'vikix-office)
;;; vikix-office.el ends here
