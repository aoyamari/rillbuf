;;; rillbuf.el --- OpenUI Lang renderer for Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; Author: aoyamari
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: hypermedia, tools, convenience

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; rillbuf: an OpenUI Lang renderer for Emacs.
;;
;; OpenUI Lang is the language models use to answer with a user interface
;; instead of prose (https://www.openui.com).  rillbuf draws such answers as
;; Emacs buffers while they stream in: cards are boxed sections that fold with
;; TAB, buttons are button.el buttons, links open with `browse-url', and the
;; raw program sits in its own buffer next door.
;;
;; A small Node sidecar runs the official OpenUI runtime (parsing, state,
;; queries, actions) and sends evaluated trees; Emacs draws them and runs the
;; tools that queries call (`rillbuf-define-tool').
;;
;; Commands:
;;   M-x rillbuf-ask           ask the model; in an answer buffer, a follow-up
;;   M-x rillbuf-replay-file   stream a recorded answer (.jsonl) or program (.oui)
;;   M-x rillbuf-render-file   show a program at once
;;   M-x rillbuf-stream-file   draw what is written to a named pipe
;;
;; In an answer buffer, C-h m lists the keys.

;;; Code:

(eval-and-compile
  (let ((dir (file-name-directory (or load-file-name
                                      (bound-and-true-p byte-compile-current-file)
                                      buffer-file-name))))
    (add-to-list 'load-path (expand-file-name "rillbuf-components" dir))))

(require 'cl-lib)
(require 'subr-x)
(require 'rillbuf-render)
(require 'rillbuf-bridge)
(require 'rillbuf-source)
(require 'rillbuf-layout)
(require 'rillbuf-content)
(require 'rillbuf-buttons)
(require 'rillbuf-markdown)
(require 'rillbuf-forms)
(require 'rillbuf-display)
(require 'rillbuf-charts)

(defcustom rillbuf-examples-directory (expand-file-name "examples/" rillbuf--root)
  "Where `rillbuf-replay-file' starts looking."
  :type 'directory
  :group 'rillbuf)

(defcustom rillbuf-continue-conversation-function #'rillbuf-follow-up
  "Function called with the event of an @ToAssistant action: a follow-up.
The event is an alist of humanFriendlyMessage, params (context), formState.
The default asks the model in the same buffer; `rillbuf-show-follow-up' only
shows the message."
  :type 'function
  :group 'rillbuf)

(defcustom rillbuf-record-directory nil
  "When non-nil, every answer from the model is also saved in this directory.
The files are recorded streams (.jsonl) that `rillbuf-replay-file' plays back
with their timing."
  :type '(choice (const :tag "Don't record" nil) directory)
  :group 'rillbuf)

(defcustom rillbuf-action-functions nil
  "Functions called with the event of a custom action, such as @CopyToClipboard.
The event is an alist: type (the action name), params (its arguments by name)."
  :type 'hook
  :group 'rillbuf)

;;;; Tools for Query and Mutation

(defvar rillbuf-tools (make-hash-table :test #'equal)
  "Tools that Query and Mutation statements can call, by name.")

(defmacro rillbuf-define-tool (name arglist docstring &rest body)
  "Define tool NAME (a string) for Query(NAME, ...) and Mutation(NAME, ...).
ARGLIST takes one argument, the call's arguments as an alist.  BODY returns
JSON-ready data: alists or hash tables for objects, vectors or lists for arrays,
:false for false.  The function is named rillbuf-tool-NAME."
  (declare (indent 2) (doc-string 3))
  (let ((fn (intern (format "rillbuf-tool-%s" name))))
    `(progn
       (defun ,fn ,arglist ,docstring ,@body)
       (puthash ,name #',fn rillbuf-tools)
       #',fn)))

(defun rillbuf--alist-p (value)
  "Non-nil when VALUE is an alist with symbol or string keys."
  (and (consp value)
       (cl-every (lambda (cell) (and (consp cell) (car cell)
                                     (or (symbolp (car cell)) (stringp (car cell)))))
                 value)))

(defun rillbuf--json-value (value)
  "VALUE in the shapes `json-serialize' takes.
nil is null, and a list that is not an alist is an array."
  (cond ((null value) :null)
        ((memq value '(t :false :null)) value)
        ((or (stringp value) (numberp value) (hash-table-p value)) value)
        ((vectorp value) (vconcat (mapcar #'rillbuf--json-value value)))
        ((rillbuf--alist-p value)
         (mapcar (lambda (cell) (cons (if (symbolp (car cell)) (car cell) (intern (car cell)))
                                      (rillbuf--json-value (cdr cell))))
                 value))
        ((consp value) (vconcat (mapcar #'rillbuf--json-value value)))
        (t (format "%s" value))))

;;;; Buffer state

(defvar-local rillbuf--process nil "This buffer's sidecar process.")
(defvar-local rillbuf--library nil "This buffer's LibrarySpec file, or nil for the default.")
(defvar-local rillbuf--frame nil "The latest frame from the sidecar.")
(defvar-local rillbuf--status nil
  "Where the answer is: a plist with :state (streaming, done, cancelled, exited),
:source, :chars received and :message.")
(defvar-local rillbuf--title nil "What this answer is: a file name or a prompt.")
(defvar-local rillbuf--source-buffer nil "The raw source buffer of this answer.")
(defvar-local rillbuf--drawn-width nil "The width the buffer was last drawn at.")
(defvar-local rillbuf--pipe nil "The process reading a pipe into this answer.")

(defvar rillbuf-ask-history nil "Questions asked with `rillbuf-ask'.")

;;;; Talking to the sidecar

(defun rillbuf--send (message)
  "Send MESSAGE (a plist) to this buffer's sidecar, starting one when needed."
  (unless (rillbuf-bridge-live-p rillbuf--process)
    (setq rillbuf--process (rillbuf-bridge-start (current-buffer) #'rillbuf--handle
                                                 rillbuf--library))
    (rillbuf-bridge-send rillbuf--process
                         (list :type "tools"
                               :names (vconcat (hash-table-keys rillbuf-tools)))))
  (rillbuf-bridge-send rillbuf--process message))

(defun rillbuf--handle (messages)
  "Act on MESSAGES from the sidecar, then draw the latest frame among them."
  (let (frame)
    (dolist (m messages)
      (pcase (alist-get 'type m)
        ("frame" (setq frame m))
        ("text" (rillbuf--on-text m))
        ("thinking" (setq rillbuf--status
                          (plist-put rillbuf--status :thinking (alist-get 'chars m))))
        ("stream" (rillbuf--on-stream m))
        ("event" (rillbuf--on-event (alist-get 'event m)))
        ("tool_call" (rillbuf--on-tool-call m))
        ("state" (rillbuf--on-state m))
        ("exit" (rillbuf--on-exit m))))
    (when frame
      (setq rillbuf--frame frame)
      (rillbuf-redraw))
    (force-mode-line-update)))

(defun rillbuf--source ()
  "This answer's source buffer."
  (unless (buffer-live-p rillbuf--source-buffer)
    (setq rillbuf--source-buffer (rillbuf-source-buffer-for (current-buffer))))
  rillbuf--source-buffer)

(defun rillbuf--on-stream (m)
  "Follow the stream lifecycle message M."
  (pcase (alist-get 'status m)
    ("start"
     (rillbuf-clear-folds)
     (rillbuf-source-reset (rillbuf--source))
     (setq rillbuf--status (list :state 'streaming :source (alist-get 'source m) :chars 0
                                 :model (alist-get 'model m))))
    ("end"
     (rillbuf-source-set (rillbuf--source) (or (alist-get 'program m) ""))
     (setq rillbuf--status
           (plist-put rillbuf--status :state
                      (cond ((alist-get 'cancelled m) 'cancelled)
                            ((alist-get 'failed m) 'failed)
                            (t 'done)))))
    ("error"
     (setq rillbuf--status (plist-put rillbuf--status :message (alist-get 'message m)))
     (message "rillbuf: %s" (alist-get 'message m)))))

(defun rillbuf--on-text (m)
  "Add the text of M to the source buffer."
  (let ((text (alist-get 'text m)))
    (rillbuf-source-append (rillbuf--source) text)
    (setq rillbuf--status (plist-put rillbuf--status :chars
                                     (+ (or (plist-get rillbuf--status :chars) 0) (length text))))))

(defun rillbuf--on-event (event)
  "Act on host EVENT from an action: open a URL, follow up, or a custom action."
  (pcase (alist-get 'type event)
    ("open_url" (funcall rillbuf-open-url-function (alist-get 'url (alist-get 'params event))))
    ("continue_conversation" (funcall rillbuf-continue-conversation-function event))
    (_ (run-hook-with-args 'rillbuf-action-functions event))))

(defun rillbuf--on-tool-call (m)
  "Run the tool M asks for and send its result or error back."
  (let* ((id (alist-get 'id m))
         (name (alist-get 'tool m))
         (fn (gethash name rillbuf-tools)))
    (condition-case err
        (if fn
            (rillbuf--send (list :type "tool_result" :id id
                                 :result (rillbuf--json-value (funcall fn (alist-get 'args m)))))
          (rillbuf--send (list :type "tool_result" :id id :error (format "No tool %s" name))))
      (error (rillbuf--send (list :type "tool_result" :id id
                                  :error (error-message-string err)))))))

(defun rillbuf--on-exit (m)
  "The sidecar ended (M says how)."
  (setq rillbuf--process nil
        rillbuf--status (list :state 'exited :message (alist-get 'message m)))
  (message "rillbuf: the sidecar stopped (%s); it restarts with the next command"
           (alist-get 'message m)))

(defun rillbuf--set-input (key value)
  "Set the form field of node KEY to VALUE in the runtime."
  (if (alist-get 'streaming rillbuf--frame)
      (message "rillbuf: fields can be set once the answer has finished")
    (rillbuf--send (list :type "input" :key key :value (rillbuf--json-value value)))))

(defvar-local rillbuf--state nil
  "The state store the sidecar last sent: (STATE), STATE an alist of $variables.")

(defvar-local rillbuf--show-state nil
  "Non-nil when the next state from the sidecar is to be shown.")

(defun rillbuf--on-state (m)
  "Keep the state store M carries, and show it when it was asked for."
  (setq rillbuf--state (list (alist-get 'state m)))
  (when rillbuf--show-state
    (setq rillbuf--show-state nil)
    (let ((state (car rillbuf--state))
          (title rillbuf--title))
      (with-help-window (format "*rillbuf state: %s*" title)
        (if (null state)
            (princ "No $variables.\n")
          (dolist (cell state)
            (princ (format "%-16s %s\n" (car cell)
                           (string-trim (pp-to-string (cdr cell)))))))))))

(defun rillbuf-show-state ()
  "Show the $variables of this answer and their values."
  (interactive)
  (setq rillbuf--show-state t)
  (rillbuf--send (list :type "state")))

(defun rillbuf--form-errors (key)
  "Keys of the fields with an error in the forms around node KEY."
  (let (forms fields)
    (rillbuf-walk-nodes (alist-get 'root rillbuf--frame)
                        (lambda (node)
                          (when (and (equal (rillbuf-node-type node) "Form")
                                     (string-prefix-p (concat (rillbuf-node-key node) "/") key))
                            (push node forms))))
    (dolist (form forms)
      (rillbuf-walk-nodes form (lambda (node)
                                 (when (alist-get 'error (rillbuf-node-field node))
                                   (cl-pushnew (rillbuf-node-key node) fields :test #'equal)))))
    (nreverse fields)))

(defun rillbuf--run-action (key prop)
  "Ask the sidecar to run action PROP of node KEY.
A button in a form waits until no field of the form has an error."
  (let ((errors (rillbuf--form-errors key)))
    (cond ((alist-get 'streaming rillbuf--frame)
           (message "rillbuf: actions run once the answer has finished"))
          (errors
           (mapc #'rillbuf-touch errors)
           (rillbuf-redraw)
           (goto-char (cadr (gethash (car errors) rillbuf--block-table)))
           (message "rillbuf: %d field%s to fix first" (length errors)
                    (if (cdr errors) "s" "")))
          (t (rillbuf--send (list :type "action" :key key :prop prop))))))

(defun rillbuf-show-follow-up (event)
  "Show the follow-up message of EVENT in the echo area."
  (message "rillbuf: follow-up for the assistant: %s" (alist-get 'humanFriendlyMessage event)))

(defun rillbuf-follow-up (event)
  "Ask the model the follow-up of @ToAssistant EVENT, in this buffer.
The action's context and form state go with the message."
  (let ((prompt (alist-get 'humanFriendlyMessage event)))
    (setq rillbuf--title prompt)
    (rillbuf--send (rillbuf--ask-message prompt
                                         (alist-get 'context (alist-get 'params event))
                                         (alist-get 'formState event)))))

(defun rillbuf--ask-message (prompt &optional context form-state)
  "The ask message for PROMPT, with CONTEXT and FORM-STATE when present."
  (append (list :type "ask" :prompt prompt)
          (when context (list :context (rillbuf--json-value context)))
          (when form-state (list :formState (rillbuf--json-value form-state)))
          (when rillbuf-record-directory
            (list :record (expand-file-name
                           (format "%s-%s.jsonl" (format-time-string "%Y%m%d-%H%M%S")
                                   (rillbuf--slug prompt))
                           rillbuf-record-directory)))))

(defun rillbuf--slug (text)
  "TEXT as a short file-name part."
  (let ((slug (replace-regexp-in-string "[^a-z0-9]+" "-" (downcase text))))
    (string-trim (truncate-string-to-width slug 40) "-" "-")))

;;;; Drawing

(defun rillbuf--width ()
  "Columns to draw at: the window's width, at most `rillbuf-max-width'."
  (or rillbuf-fixed-width
      (let ((w (get-buffer-window (current-buffer) t)))
        (max 20 (min rillbuf-max-width (1- (if w (window-body-width w) 80)))))))

(defun rillbuf--problem-blocks (frame ctx)
  "Blocks listing the problems FRAME reports, drawn in CTX, after a blank line."
  (let* ((errors (append (alist-get 'errors frame) nil))
         (n (length errors))
         (title (format "%d problem%s in this answer (e for details)"
                        n (if (= n 1) "" "s"))))
    (when errors
      (list (rillbuf-block
             "#problems"
             (append (list "" (propertize title 'face 'rillbuf-diagnostic))
                     (mapcar (lambda (e)
                               (propertize (format "⚠ %s%s: %s" (alist-get 'code e)
                                                   (if-let ((id (alist-get 'statementId e)))
                                                       (format " in %s" id) "")
                                                   (alist-get 'message e))
                                           'face 'rillbuf-subtle))
                             errors))
             ctx)))))

(defun rillbuf-redraw ()
  "Draw the latest frame again: after a fold, a resize, a change of options."
  (interactive)
  (let* ((frame rillbuf--frame)
         (streaming (alist-get 'streaming frame))
         (ctx (rillbuf-ctx-create :width (rillbuf--width) :streaming streaming))
         (root (alist-get 'root frame)))
    (setq rillbuf--drawn-width (rillbuf-ctx-width ctx))
    (rillbuf-render-blocks
     (append (when root (rillbuf-render-node root ctx))
             (unless streaming (rillbuf--problem-blocks frame ctx))))))

(defun rillbuf--on-window-size-change (_window)
  "Draw again when the buffer's window width changed."
  (when (and rillbuf--frame (not rillbuf-fixed-width)
             (not (eql (rillbuf--width) rillbuf--drawn-width)))
    (rillbuf-redraw)))

(defun rillbuf--problem-count ()
  "How many problems the latest frame reports."
  (length (alist-get 'errors rillbuf--frame)))

(defun rillbuf--mode-line ()
  "The mode line's process part: a short sign of where the answer is."
  (pcase (plist-get rillbuf--status :state)
    ('streaming " ⟳")
    ('done (let ((n (rillbuf--problem-count))) (if (> n 0) (format " ✓ %d⚠" n) " ✓")))
    ('cancelled " ⏹")
    ((or 'failed 'exited) " ✗")
    (_ "")))

(defun rillbuf--status-text ()
  "Where the answer is, in words, for the header line."
  (let ((chars (or (plist-get rillbuf--status :chars) 0)))
    (pcase (plist-get rillbuf--status :state)
      ('streaming (let ((thinking (plist-get rillbuf--status :thinking))
                        (model (plist-get rillbuf--status :model)))
                    (cond ((> chars 0) (format "streaming… %d chars" chars))
                          (thinking (format "thinking… %d chars" thinking))
                          (model (format "asking %s…" model))
                          (t "waiting…"))))
      ('failed (format "failed: %s" (or (plist-get rillbuf--status :message) "?")))
      ('done (let ((n (rillbuf--problem-count)))
               (if (> n 0) (format "done, %d problem%s (e)" n (if (= n 1) "" "s")) "done")))
      ('cancelled "cancelled")
      ('exited "sidecar stopped")
      (_ ""))))

(defun rillbuf--header-line ()
  "The header line: what this answer is, where it is, and the main keys."
  (concat " " (propertize (or rillbuf--title "OpenUI answer") 'face 'rillbuf-heading)
          " " (propertize (rillbuf--status-text) 'face 'rillbuf-subtle)
          (propertize "   TAB fold · RET press · s source · C-h m keys" 'face 'rillbuf-subtle)))

;;;; Commands

(defun rillbuf-cycle ()
  "Fold or unfold the card or accordion section at point, as TAB on an Org heading.
Outside any card, move to the next button."
  (interactive)
  (let ((key (get-text-property (point) 'rillbuf-section)))
    (if (not key)
        (forward-button 1 t)
      (rillbuf-set-folded key (not (rillbuf-folded-p key)))
      (rillbuf-redraw)
      (when-let ((top (gethash (concat key "#top") rillbuf--block-table)))
        (goto-char (cadr top))))))

(defun rillbuf--section-keys ()
  "Keys of the foldable cards in the buffer, in order."
  (delq nil (mapcar (lambda (record)
                      (let ((key (car record)))
                        (when (string-suffix-p "#top" key) (substring key 0 -4))))
                    rillbuf--blocks)))

(defun rillbuf-cycle-global ()
  "Fold every card, or unfold them all when some are folded (as S-TAB in Org)."
  (interactive)
  (let* ((keys (rillbuf--section-keys))
         (any-folded (cl-some #'rillbuf-folded-p keys)))
    (dolist (key keys) (rillbuf-set-folded key (not any-folded)))
    (rillbuf-redraw)))

(defun rillbuf--section-starts ()
  "Start positions of the card tops in the buffer."
  (mapcar (lambda (key) (marker-position (cadr (gethash (concat key "#top") rillbuf--block-table))))
          (rillbuf--section-keys)))

(defun rillbuf-next-section ()
  "Move to the next card."
  (interactive)
  (let ((next (cl-find-if (lambda (p) (> p (point))) (rillbuf--section-starts))))
    (if next (goto-char next) (user-error "No next card"))))

(defun rillbuf-previous-section ()
  "Move to the previous card."
  (interactive)
  (let ((prev (cl-find-if (lambda (p) (< p (line-beginning-position)))
                          (reverse (rillbuf--section-starts)))))
    (if prev (goto-char prev) (user-error "No previous card"))))

(defun rillbuf-show-source ()
  "Switch to the raw OpenUI Lang of this answer (C-c C-c there comes back)."
  (interactive)
  (pop-to-buffer-same-window (rillbuf--source)))

(defun rillbuf-show-problems ()
  "List the problems the last answer reported, with the runtime's hints."
  (interactive)
  (let ((errors (append (alist-get 'errors rillbuf--frame) nil)))
    (if (null errors)
        (message "rillbuf: no problems in this answer")
      (with-help-window "*rillbuf-problems*"
        (dolist (e errors)
          (princ (format "%s/%s%s%s\n  %s\n%s\n"
                         (alist-get 'source e) (alist-get 'code e)
                         (if-let ((id (alist-get 'statementId e))) (format " in %s" id) "")
                         (if-let ((c (alist-get 'component e))) (format " (%s)" c) "")
                         (alist-get 'message e)
                         (if-let ((h (alist-get 'hint e))) (format "  hint: %s\n" h) ""))))))))

(defun rillbuf-cancel ()
  "Stop the answer that is streaming; what arrived stays."
  (interactive)
  (when (process-live-p rillbuf--pipe) (delete-process rillbuf--pipe))
  (rillbuf--send (list :type "cancel")))

(defvar rillbuf-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "TAB") #'rillbuf-cycle)
    (define-key map (kbd "<backtab>") #'rillbuf-cycle-global)
    (define-key map (kbd "n") #'forward-button)
    (define-key map (kbd "p") #'backward-button)
    (define-key map (kbd "C-c C-n") #'rillbuf-next-section)
    (define-key map (kbd "C-c C-p") #'rillbuf-previous-section)
    (define-key map (kbd "s") #'rillbuf-show-source)
    (define-key map (kbd "e") #'rillbuf-show-problems)
    (define-key map (kbd "g") #'rillbuf-redraw)
    (define-key map (kbd "v") #'rillbuf-show-state)
    (define-key map (kbd "]") #'rillbuf-next-tab)
    (define-key map (kbd "[") #'rillbuf-previous-tab)
    (define-key map (kbd "C-c C-k") #'rillbuf-cancel)
    (define-key map (kbd "a") #'rillbuf-ask)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap of `rillbuf-mode'.")

(define-derived-mode rillbuf-mode special-mode "rillbuf"
  "Major mode for an OpenUI answer drawn by rillbuf.

The answer is drawn while it streams in.  Cards fold like Org headings, buttons
are ordinary Emacs buttons (RET or mouse-1), and links open with `browse-url'.
RET on a form field edits it in the minibuffer (a text area in a buffer of its
own, C-c C-c to set it), and ] and [ switch tabs.  The raw OpenUI Lang is in a
buffer of its own: `s' shows it, and C-x b goes back and forth as between any
two buffers.

\\{rillbuf-mode-map}"
  (setq truncate-lines t)
  (buffer-disable-undo)
  (setq-local line-move-ignore-invisible t)
  (setq-local buffer-invisibility-spec '(t))
  (setq-local mode-line-process '(:eval (rillbuf--mode-line)))
  (setq-local header-line-format '(:eval (rillbuf--header-line)))
  (setq-local revert-buffer-function (lambda (&rest _) (rillbuf-redraw)))
  (setq-local rillbuf-action-function #'rillbuf--run-action)
  (setq-local rillbuf-input-function #'rillbuf--set-input)
  (add-hook 'kill-buffer-hook #'rillbuf--on-kill nil t)
  (add-hook 'window-size-change-functions #'rillbuf--on-window-size-change nil t))

(defun rillbuf--on-kill ()
  "Stop the sidecar and drop the source buffer with the answer."
  (when (process-live-p rillbuf--pipe) (delete-process rillbuf--pipe))
  (rillbuf-bridge-stop rillbuf--process)
  (when (buffer-live-p rillbuf--source-buffer)
    (kill-buffer rillbuf--source-buffer)))

(defun rillbuf--answer-buffer (name &optional new)
  "The answer buffer called *rillbuf: NAME*, in `rillbuf-mode'.
With NEW, a new buffer even when one has that name."
  (let* ((full (format "*rillbuf: %s*" name))
         (buffer (if new (generate-new-buffer full) (get-buffer-create full))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'rillbuf-mode) (rillbuf-mode))
      (setq rillbuf--title name))
    buffer))

;;;###autoload
(defun rillbuf-replay-file (file &optional speed)
  "Stream FILE into an answer buffer, as if a model were answering.
FILE is a recorded stream (.jsonl, with the recorded timing) or an OpenUI Lang
program (.oui), sent in small chunks.  With a prefix argument, ask for SPEED
\(2 is twice as fast)."
  (interactive
   (list (read-file-name "Replay OpenUI answer: " rillbuf-examples-directory nil t)
         (when current-prefix-arg (read-number "Speed: " 1.0))))
  (let ((buffer (rillbuf--answer-buffer (file-name-nondirectory file))))
    (with-current-buffer buffer
      (rillbuf--send (list :type "replay" :path (expand-file-name file) :speed (or speed 1.0))))
    (pop-to-buffer-same-window buffer)
    buffer))

;;;###autoload
(defun rillbuf-render-string (text &optional name)
  "Show OpenUI Lang TEXT at once in the answer buffer NAME (default \"answer\")."
  (let ((buffer (rillbuf--answer-buffer (or name "answer"))))
    (with-current-buffer buffer
      (rillbuf--send (list :type "load" :text text)))
    buffer))

;;;###autoload
(defun rillbuf-render-file (file)
  "Show the OpenUI Lang program in FILE at once (no streaming)."
  (interactive (list (read-file-name "Render OpenUI file: " rillbuf-examples-directory nil t)))
  (pop-to-buffer-same-window
   (rillbuf-render-string (with-temp-buffer
                            (insert-file-contents file)
                            (buffer-string))
                          (file-name-nondirectory file))))

;;;###autoload
(defun rillbuf-ask (prompt &optional new)
  "Ask the model PROMPT and draw its answer as it streams in.
In an answer buffer this is a follow-up in the same conversation; elsewhere,
or with a prefix argument (NEW), it starts a new conversation in a new buffer.
The model is DeepSeek's, set up as docs/deepseek.md says."
  (interactive
   (let ((follow-up (and (derived-mode-p 'rillbuf-mode) (not current-prefix-arg))))
     (list (read-string (if follow-up "Follow-up: " "Ask (OpenUI): ") nil 'rillbuf-ask-history)
           (not follow-up))))
  (when (string-blank-p prompt) (user-error "Nothing to ask"))
  (let ((buffer (if (or new (not (derived-mode-p 'rillbuf-mode)))
                    (rillbuf--answer-buffer (truncate-string-to-width prompt 40 nil nil "…") t)
                  (current-buffer))))
    (with-current-buffer buffer
      (setq rillbuf--title prompt)
      (rillbuf--send (rillbuf--ask-message prompt)))
    (pop-to-buffer-same-window buffer)
    buffer))

;;;###autoload
(defun rillbuf-stream-file (file &optional name)
  "Draw the OpenUI Lang written to FILE, such as a named pipe, as it arrives.
The answer ends when the writer closes it.  scripts/rillbuf-view uses this to
show what another program prints.  NAME names the buffer."
  (interactive (list (read-file-name "Stream OpenUI from: " nil nil t)))
  (let ((buffer (rillbuf--answer-buffer (or name (file-name-nondirectory file)))))
    (with-current-buffer buffer
      (when (process-live-p rillbuf--pipe) (delete-process rillbuf--pipe))
      (setq rillbuf--pipe
            (make-process
             :name "rillbuf-pipe"
             :command (list "cat" (expand-file-name file))
             :connection-type 'pipe
             :coding 'utf-8-unix
             :noquery t
             :stderr (get-buffer-create rillbuf-bridge-log-buffer)
             :filter (lambda (_proc text)
                       (when (buffer-live-p buffer)
                         (with-current-buffer buffer
                           (rillbuf--send (list :type "chunk" :text text)))))
             :sentinel (lambda (proc _event)
                         (when (and (memq (process-status proc) '(exit signal))
                                    (buffer-live-p buffer))
                           (with-current-buffer buffer
                             (rillbuf--send (list :type "end"))))))))
    (pop-to-buffer-same-window buffer)
    buffer))

(provide 'rillbuf)
;;; rillbuf.el ends here
