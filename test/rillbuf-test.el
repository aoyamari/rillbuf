;;; rillbuf-test.el --- Tests for rillbuf  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Run with `make test-elisp'.  The tests drive the real sidecar (Node).
;;
;; Snapshots: each test/snapshots/NAME.oui is rendered through the sidecar and the
;; buffer text is compared with NAME.txt.  A first line "// width: N" sets the
;; width (default 78).  RILLBUF_UPDATE_SNAPSHOTS=1 rewrites the .txt files.

;;; Code:

(require 'ert)
(require 'rillbuf)

(defconst rillbuf-test-dir
  (file-name-directory (or load-file-name buffer-file-name))
  "The test/ folder.")

(defconst rillbuf-test-snapshot-dir (expand-file-name "snapshots" rillbuf-test-dir)
  "Where the snapshot programs and their expected text live.")

;;;; Helpers

(defun rillbuf-test-read (file)
  "The contents of FILE."
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

(defun rillbuf-test-width (program)
  "The width PROGRAM asks for in a \"// width: N\" line, or 78."
  (if (string-match "^// width: \\([0-9]+\\)" program)
      (string-to-number (match-string 1 program))
    78))

(defun rillbuf-test-wait (pred &optional timeout)
  "Read sidecar output until PRED returns non-nil, or fail after TIMEOUT seconds."
  (let ((deadline (+ (float-time) (or timeout 10))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output rillbuf--process 0.02))
    (unless (funcall pred) (error "Timed out waiting"))))

(defun rillbuf-test-settle ()
  "Read what the sidecar still sends after the end of a stream (re-renders)."
  (let ((deadline (+ (float-time) 0.15)))
    (while (< (float-time) deadline)
      (accept-process-output rillbuf--process 0.03))))

(defun rillbuf-test-done-p ()
  "Non-nil when the current answer has finished."
  (memq (plist-get rillbuf--status :state) '(done cancelled exited)))

(defmacro rillbuf-test-with-answer (spec &rest body)
  "Run BODY in a fresh answer buffer that shows a program.
SPEC is (PROGRAM &key width library): the program is loaded through the sidecar
and BODY runs once the answer is complete."
  (declare (indent 1))
  (let ((buf (make-symbol "buf")))
    `(let* ((rillbuf-fixed-width (or ,(plist-get (cdr spec) :width) 78))
            (,buf (generate-new-buffer "*rillbuf: test*")))
       (unwind-protect
           (with-current-buffer ,buf
             (rillbuf-mode)
             (setq rillbuf--library ,(plist-get (cdr spec) :library))
             (rillbuf--send (list :type "load" :text ,(car spec)))
             (rillbuf-test-wait #'rillbuf-test-done-p)
             (rillbuf-test-settle)
             ,@body)
         (kill-buffer ,buf)))))

(defun rillbuf-test-text ()
  "The buffer's text without properties."
  (buffer-substring-no-properties (point-min) (point-max)))

(defun rillbuf-test-fresh-render (frame width)
  "The text of FRAME drawn from scratch WIDTH columns wide."
  (let ((rillbuf-fixed-width width))
    (with-temp-buffer
      (rillbuf-mode)
      (setq rillbuf--frame frame)
      (rillbuf-redraw)
      (rillbuf-test-text))))

(defun rillbuf-test-frame-types (value &optional acc)
  "The component names in wire VALUE, added to ACC."
  (cond ((rillbuf-node-p value)
         (setq acc (cl-adjoin (rillbuf-node-type value) acc :test #'equal))
         (dolist (cell (alist-get 'props value) acc)
           (setq acc (rillbuf-test-frame-types (cdr cell) acc))))
        ((vectorp value)
         (dolist (v (append value nil) acc) (setq acc (rillbuf-test-frame-types v acc))))
        ((and (consp value) (consp (car value)))
         (dolist (cell value acc) (setq acc (rillbuf-test-frame-types (cdr cell) acc))))
        (t acc)))

;;;; Snapshots

(defvar rillbuf-test-rendered-types nil
  "Component names found in snapshots that matched their golden text.")

(defvar rillbuf-test-failed-types nil
  "Component names a snapshot showed as unsupported or failing to render.")

(defun rillbuf-test-note-types (types text)
  "Record TYPES from a snapshot whose buffer TEXT matched its golden file."
  (dolist (type types)
    (if (or (string-match-p (regexp-quote (format "[unsupported: %s]" type)) text)
            (string-match-p (regexp-quote (format "[%s failed to render" type)) text))
        (cl-pushnew type rillbuf-test-failed-types :test #'equal)
      (cl-pushnew type rillbuf-test-rendered-types :test #'equal))))

(defun rillbuf-test-snapshot (name)
  "Render snapshot NAME and compare it with its .txt file.
Returns the component names its final frame holds."
  (let* ((oui (expand-file-name (concat name ".oui") rillbuf-test-snapshot-dir))
         (txt (expand-file-name (concat name ".txt") rillbuf-test-snapshot-dir))
         (program (rillbuf-test-read oui))
         (width (rillbuf-test-width program))
         types)
    (rillbuf-test-with-answer (program :width width)
      (rillbuf-check-blocks)
      (setq types (rillbuf-test-frame-types (alist-get 'root rillbuf--frame)))
      (let ((text (rillbuf-test-text)))
        (if (or (getenv "RILLBUF_UPDATE_SNAPSHOTS") (not (file-exists-p txt)))
            (with-temp-file txt (insert text))
          (should (equal text (rillbuf-test-read txt))))
        (rillbuf-test-note-types types text)))
    types))

(defun rillbuf-test-snapshot-names ()
  "The snapshot programs, by name."
  (mapcar #'file-name-sans-extension
          (directory-files rillbuf-test-snapshot-dir nil "\\.oui\\'")))

(dolist (name (rillbuf-test-snapshot-names))
  (eval `(ert-deftest ,(intern (format "rillbuf-snapshot/%s" name)) ()
           ,(format "Snapshot %s.oui renders as %s.txt." name name)
           (rillbuf-test-snapshot ,name))
        t))

;;;; Streaming

(defun rillbuf-test-stream (program chunk-size check)
  "Stream PROGRAM in chunks of CHUNK-SIZE characters, one frame per chunk.
After every frame, CHECK runs in the answer buffer with the frame."
  (let ((rillbuf-fixed-width 78)
        (buf (generate-new-buffer "*rillbuf: stream-test*")))
    (unwind-protect
        (with-current-buffer buf
          (rillbuf-mode)
          (let ((i 0) (n (length program)))
            (while (< i n)
              (let ((seq (alist-get 'seq rillbuf--frame)))
                (rillbuf--send (list :type "chunk" :text (substring program i (min n (+ i chunk-size)))))
                (setq i (+ i chunk-size))
                ;; A chunk that does not change the tree sends no frame: wait briefly.
                (let ((deadline (+ (float-time) 0.3)))
                  (while (and (equal seq (alist-get 'seq rillbuf--frame)) (< (float-time) deadline))
                    (accept-process-output rillbuf--process 0.01)))
                (unless (equal seq (alist-get 'seq rillbuf--frame))
                  (funcall check rillbuf--frame))))
            (rillbuf--send (list :type "end"))
            (rillbuf-test-wait #'rillbuf-test-done-p)
            (rillbuf-test-settle)
            (funcall check rillbuf--frame)))
      (kill-buffer buf))))

(ert-deftest rillbuf-streaming-equals-fresh-render ()
  "After every streamed frame the buffer equals that frame drawn from scratch."
  (let ((frames 0))
    (rillbuf-test-stream
     (rillbuf-test-read (expand-file-name "examples/tickets-basic.oui" rillbuf--root)) 9
     (lambda (frame)
       (setq frames (1+ frames))
       (rillbuf-check-blocks)
       (should (equal (rillbuf-test-text) (rillbuf-test-fresh-render frame 78)))))
    (should (> frames 10))))

(ert-deftest rillbuf-streaming-shows-no-errors-midway ()
  "Problems appear only once the stream has ended."
  (rillbuf-test-stream
   "root = Stack([a, b])\na = TextContent(\"one\")\nb = FooChart(\"x\")\n" 6
   (lambda (frame)
     (if (alist-get 'streaming frame)
         (should-not (string-match-p "problem" (rillbuf-test-text)))
       (should (string-match-p "1 problem in this answer" (rillbuf-test-text)))))))

(ert-deftest rillbuf-point-stays-in-its-block ()
  "Point stays on the same text when blocks before it change."
  (let ((rillbuf-fixed-width 78)
        (buf (generate-new-buffer "*rillbuf: point-test*")))
    (unwind-protect
        (with-current-buffer buf
          (rillbuf-mode)
          (rillbuf--send (list :type "load" :text "root = Stack([a, b])\na = TextContent(\"short\")\nb = TextContent(\"the line point is on\")\n"))
          (rillbuf-test-wait #'rillbuf-test-done-p)
          (goto-char (point-min))
          (search-forward "point is")
          (let ((col (current-column)))
            (rillbuf--send (list :type "load" :text "root = Stack([a, b])\na = TextContent(\"a much longer first block that now wraps onto a second line of the buffer, pushing everything down\")\nb = TextContent(\"the line point is on\")\n"))
            (rillbuf-test-wait (lambda () (and (rillbuf-test-done-p)
                                               (string-match-p "much longer" (rillbuf-test-text)))))
            (should (equal (buffer-substring-no-properties (line-beginning-position) (line-end-position))
                           "the line point is on"))
            (should (= (current-column) col))))
      (kill-buffer buf))))

;;;; Behaviour

(ert-deftest rillbuf-card-folds-like-org ()
  "TAB folds a card: the body is invisible, the header stays, the arrow turns."
  (rillbuf-test-with-answer ("root = Card([CardHeader(\"Title\"), TextContent(\"Body text\")])\n")
    (goto-char (point-min))
    (search-forward "Body")
    (rillbuf-cycle)
    (should (string-prefix-p "╭▸" (rillbuf-test-text)))
    (goto-char (point-min))
    (search-forward "Body")
    (should (invisible-p (point)))
    (goto-char (point-min))
    (search-forward "Title")
    (should-not (invisible-p (point)))
    (rillbuf-cycle)
    (goto-char (point-min))
    (search-forward "Body")
    (should-not (invisible-p (point)))
    (should (string-prefix-p "╭▾" (rillbuf-test-text)))))

(ert-deftest rillbuf-button-runs-its-action ()
  "RET on a button reaches the sidecar, and its host event comes back."
  (let* ((opened nil)
         (rillbuf-open-url-function (lambda (url) (setq opened url))))
    (rillbuf-test-with-answer ("root = Buttons([Button(\"Docs\", @OpenUrl(\"https://www.openui.com\"))])\n")
      (goto-char (point-min))
      (search-forward "Docs")
      (push-button (1- (point)))
      (rillbuf-test-wait (lambda () opened))
      (should (equal opened "https://www.openui.com")))))

(ert-deftest rillbuf-buttons-wait-for-the-end ()
  "While streaming, buttons are drawn inactive."
  (let ((rillbuf-fixed-width 78))
    (with-temp-buffer
      (rillbuf-mode)
      (setq rillbuf--frame
            '((type . "frame") (streaming . t)
              (root . (($component . "Button") (key . "b") (id . "b") (partial . t)
                       (props . ((label . "Go")))))))
      (rillbuf-redraw)
      (goto-char (point-min))
      (should-not (button-at (1+ (point)))))))

(ert-deftest rillbuf-tool-feeds-a-query ()
  "A Query calls an Elisp tool, and its result reaches the rendered text."
  (puthash "rillbuf_test_count" (lambda (_args) '((n . 42))) rillbuf-tools)
  (unwind-protect
      (rillbuf-test-with-answer ("root = Stack([TextContent(\"Count: \" + data.n)])\ndata = Query(\"rillbuf_test_count\", {}, {n: 0})\n")
        (rillbuf-test-wait (lambda () (string-match-p "Count: 42" (rillbuf-test-text))))
        (should (string-match-p "Count: 42" (rillbuf-test-text))))
    (remhash "rillbuf_test_count" rillbuf-tools)))

(ert-deftest rillbuf-unsupported-component-is-a-diagnostic ()
  "A component without a renderer shows a diagnostic, not a blank."
  (let ((rillbuf-fixed-width 40))
    (with-temp-buffer
      (rillbuf-mode)
      (setq rillbuf--frame
            '((type . "frame") (streaming . nil)
              (root . (($component . "FooChart") (key . "root") (id . "root") (partial . nil)
                       (props . ((title . "x")))))))
      (rillbuf-redraw)
      (should (equal (rillbuf-test-text) "[unsupported: FooChart]\n")))))

(ert-deftest rillbuf-renderer-errors-stay-inside ()
  "A renderer that signals draws a diagnostic; the rest of the answer still renders."
  (puthash "RillbufTestBroken" (lambda (_node _ctx) (error "Boom")) rillbuf-components)
  (unwind-protect
      (let ((rillbuf-fixed-width 60))
        (with-temp-buffer
          (rillbuf-mode)
          (setq rillbuf--frame
                '((type . "frame") (streaming . nil)
                  (root . (($component . "Stack") (key . "root") (id . "root") (partial . nil)
                           (props . ((children . [(($component . "RillbufTestBroken") (key . "root/x")
                                                    (id . "x") (partial . nil) (props))
                                                   (($component . "TextContent") (key . "root/y")
                                                    (id . "y") (partial . nil)
                                                    (props . ((text . "still here"))))])))))))
          (rillbuf-redraw)
          (should (string-match-p "RillbufTestBroken failed to render: Boom" (rillbuf-test-text)))
          (should (string-match-p "still here" (rillbuf-test-text)))))
    (remhash "RillbufTestBroken" rillbuf-components)))

(ert-deftest rillbuf-filter-joins-split-lines ()
  "Output split mid-line, or several lines at once, gives whole messages in order."
  (let* ((got nil)
         (proc (make-pipe-process :name "rillbuf-test-pipe" :noquery t)))
    (unwind-protect
        (with-temp-buffer
          (process-put proc 'rillbuf-buffer (current-buffer))
          (process-put proc 'rillbuf-handler (lambda (msgs) (setq got (append got msgs))))
          (process-put proc 'rillbuf-pending "")
          (rillbuf--bridge-filter proc "{\"type\":\"te")
          (should-not got)
          (rillbuf--bridge-filter proc "xt\",\"text\":\"a\"}\n{\"type\":\"text\",\"text\":\"b\"}\n{\"ty")
          (should (equal (mapcar (lambda (m) (alist-get 'text m)) got) '("a" "b")))
          (rillbuf--bridge-filter proc "pe\":\"end\"}\n")
          (should (equal (alist-get 'type (car (last got))) "end")))
      (delete-process proc))))

(ert-deftest rillbuf-source-buffer-follows-the-stream ()
  "The raw source buffer holds the program, and `s' switches to it."
  (rillbuf-test-with-answer ("root = TextContent(\"hello\")\n")
    (let ((source (rillbuf--source)))
      (should (equal (with-current-buffer source (buffer-string)) "root = TextContent(\"hello\")\n"))
      (should (eq (with-current-buffer source major-mode) 'rillbuf-source-mode)))))

(provide 'rillbuf-test)
;;; rillbuf-test.el ends here
