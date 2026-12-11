;;; rillbuf-interactions-test.el --- Spec interactions replayed from Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Level 2 of the OpenUI conformance fixtures, from the Emacs side: every case
;; with an interactions.json is loaded into an answer buffer through the
;; sidecar, with the fixtures' library, and its steps are replayed as a reader
;; would.  A click pushes the rendered button; typing pushes the rendered field
;; and types the text into the minibuffer; tools are Elisp tools answering the
;; sidecar's tool_call.  Then the events Emacs received, the state store and
;; the tool calls are compared with expected (fixtures README, "Interaction
;; cases").
;;
;; The fixtures come from OPENUI_FIXTURES, or $OPENUI_REF/spec/fixtures/1.0
;; (default /tmp/openui-ref; `make ref' clones it).  Without them the tests
;; skip.

;;; Code:

(require 'ert)
(require 'ert-x)
(require 'cl-lib)
(require 'rillbuf-test)

(defconst rillbuf-itest-fixtures
  (file-name-as-directory
   (or (getenv "OPENUI_FIXTURES")
       (expand-file-name "spec/fixtures/1.0" (or (getenv "OPENUI_REF") "/tmp/openui-ref"))))
  "The conformance fixtures folder.")

(defun rillbuf-itest-cases ()
  "The fixture cases with an interactions.json, as AREA/CASE, in order."
  (when (file-directory-p rillbuf-itest-fixtures)
    (sort (mapcar (lambda (f) (directory-file-name
                               (file-name-directory (file-relative-name f rillbuf-itest-fixtures))))
                  (directory-files-recursively rillbuf-itest-fixtures "\\`interactions\\.json\\'"))
          #'string<)))

(defun rillbuf-itest-json (file)
  "FILE parsed as the sidecar's messages are (see `rillbuf-bridge')."
  (json-parse-string (rillbuf-test-read file) :object-type 'alist :array-type 'array
                     :null-object nil :false-object nil))

;;;; Comparing JSON values

(defun rillbuf-itest-object-p (value)
  "Non-nil when VALUE is a parsed JSON object."
  (and (consp value) (consp (car value)) (symbolp (caar value))))

(defun rillbuf-itest-same (a b)
  "Non-nil when JSON values A and B are equal, whatever their key order."
  (cond ((and (rillbuf-itest-object-p a) (rillbuf-itest-object-p b))
         (and (= (length a) (length b))
              (cl-every (lambda (cell)
                          (let ((other (assq (car cell) b)))
                            (and other (rillbuf-itest-same (cdr cell) (cdr other)))))
                        a)))
        ((and (vectorp a) (vectorp b))
         (and (= (length a) (length b)) (cl-every #'rillbuf-itest-same a b)))
        ((and (numberp a) (numberp b)) (= a b))
        (t (equal a b))))

;;;; Driving the answer buffer

(defun rillbuf-itest-key (id)
  "The key of the node the frame draws for statement ID, or nil."
  (cl-labels ((walk (value)
                (cond ((rillbuf-node-p value)
                       (if (equal (alist-get 'id value) id)
                           (alist-get 'key value)
                         (cl-some (lambda (cell) (walk (cdr cell))) (alist-get 'props value))))
                      ((vectorp value) (cl-some #'walk value))
                      ((rillbuf-itest-object-p value) (cl-some (lambda (c) (walk (cdr c))) value)))))
    (walk (alist-get 'root rillbuf--frame))))

(defun rillbuf-itest-button (key)
  "Where the buffer has a button for node KEY, or nil."
  (save-excursion
    (goto-char (point-min))
    (let (found)
      (while (and (not found) (< (point) (point-max)))
        (let ((b (button-at (point))))
          (if (and b (equal (button-get b 'rillbuf-key) key))
              (setq found (point))
            (goto-char (or (next-single-property-change (point) 'button) (point-max))))))
      found)))

(defun rillbuf-itest-tool (name results calls)
  "A tool NAME answering with its entry in hash table RESULTS.
Each call is pushed on the list in CALLS, a cons cell, as (NAME . ARGS)."
  (lambda (args)
    (setcar calls (cons (cons name args) (car calls)))
    (gethash name results)))

(defun rillbuf-itest-run (case)
  "Replay fixture CASE in an answer buffer; return the differences, or nil."
  (let* ((dir (expand-file-name case rillbuf-itest-fixtures))
         (spec (rillbuf-itest-json (expand-file-name "interactions.json" dir)))
         (steps (append (alist-get 'interactions spec) nil))
         (expected (alist-get 'expected spec))
         (results (make-hash-table :test #'equal))
         (calls (list nil))
         (events nil)
         (diffs nil)
         (record (lambda (event) (push event events)))
         ;; Elisp tools, and no side effects from the events.
         (rillbuf-tools (make-hash-table :test #'equal))
         (rillbuf-open-url-function #'ignore)
         (rillbuf-continue-conversation-function #'ignore)
         (rillbuf-action-functions nil)
         (rillbuf-fixed-width 78)
         (buffer (generate-new-buffer "*rillbuf: interaction*")))
    (cl-flet ((add-tool (step)
                (let ((name (alist-get 'tool step)))
                  (puthash name (alist-get 'result step) results)
                  (puthash name (rillbuf-itest-tool name results calls) rillbuf-tools))))
      ;; Tool steps before the first user step apply before the program mounts.
      (while (and steps (assq 'tool (car steps)))
        (add-tool (pop steps)))
      (advice-add 'rillbuf--on-event :before record)
      (unwind-protect
          (with-current-buffer buffer
            (rillbuf-mode)
            (setq rillbuf--library (expand-file-name "library.json" rillbuf-itest-fixtures))
            (rillbuf--send (list :type "load" :text (rillbuf-test-read
                                                     (expand-file-name "input.oui" dir))))
            (rillbuf-test-wait #'rillbuf-test-done-p)
            (rillbuf-test-quiet)
            (cl-loop
             for step in steps for i from 0
             while (null diffs)
             do (if (assq 'tool step)
                    (progn
                      (add-tool step)
                      (rillbuf--send (list :type "tools"
                                           :names (vconcat (hash-table-keys rillbuf-tools)))))
                  (let* ((typing (alist-get 'type step))
                         (id (if typing (aref typing 0) (alist-get 'click step)))
                         (key (rillbuf-itest-key id))
                         (pos (and key (rillbuf-itest-button key))))
                    (if (not pos)
                        (push (format "step %d: no button or field drawn for %s" i id) diffs)
                      (goto-char pos)
                      (if typing
                          ;; RET on the field reads its value in the minibuffer,
                          ;; where the reader clears what is there and types.
                          (let ((old (plist-get (button-get (button-at pos) 'rillbuf-data)
                                                :value)))
                            (ert-simulate-keys (vconcat (if (member old '(nil "")) ""
                                                          (kbd "C-a C-k"))
                                                        (aref typing 1) (kbd "RET"))
                              (push-button pos)))
                        (push-button pos)))))
             do (rillbuf-test-quiet))
            (setq rillbuf--state nil)
            (rillbuf--send (list :type "state"))
            (rillbuf-test-wait (lambda () rillbuf--state))
            (let ((want (append (alist-get 'events expected) nil))
                  (got (reverse events))
                  (state (car rillbuf--state)))
              (unless (and (= (length want) (length got))
                           (cl-every (lambda (w g)
                                       (cl-every (lambda (cell)
                                                   (rillbuf-itest-same (cdr cell)
                                                                       (alist-get (car cell) g)))
                                                 w))
                                     want got))
                (push (format "events: expected %S, got %S" want got) diffs))
              (dolist (cell (alist-get 'state expected))
                (unless (rillbuf-itest-same (cdr cell) (alist-get (car cell) state))
                  (push (format "state %s: expected %S, got %S"
                                (car cell) (cdr cell) (alist-get (car cell) state))
                        diffs)))
              (when (assq 'toolCalls expected)
                ;; Consecutive identical calls count once.
                (let* ((all (reverse (car calls)))
                       (made (cl-loop for c in all for prev = nil then last
                                      for last = c
                                      unless (and prev (rillbuf-itest-same
                                                        (vector (car prev) (cdr prev))
                                                        (vector (car c) (cdr c))))
                                      collect c))
                       (want (append (alist-get 'toolCalls expected) nil)))
                  (unless (and (= (length want) (length made))
                               (cl-every (lambda (w m)
                                           (and (equal (alist-get 'tool w) (car m))
                                                (rillbuf-itest-same (alist-get 'args w) (cdr m))))
                                         want made))
                    (push (format "toolCalls: expected %S, got %S" want made) diffs))))))
        (advice-remove 'rillbuf--on-event record)
        (kill-buffer buffer)))
    (nreverse diffs)))

(let ((cases (rillbuf-itest-cases)))
  (if cases
      (dolist (case cases)
        (eval `(ert-deftest ,(intern (format "rillbuf-interaction/%s" case)) ()
                 ,(format "Fixture %s replayed from an Emacs answer buffer." case)
                 (should (equal (rillbuf-itest-run ,case) nil)))
              t))
    (ert-deftest rillbuf-interaction/fixtures ()
      "The interaction fixtures are needed (`make ref')."
      (ert-skip (format "no fixtures at %s (run: make ref)" rillbuf-itest-fixtures)))))

(provide 'rillbuf-interactions-test)
;;; rillbuf-interactions-test.el ends here
