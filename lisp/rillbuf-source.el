;;; rillbuf-source.el --- The raw OpenUI Lang buffer  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Every rendered answer *rillbuf: NAME* has a source buffer *rillbuf-source:
;; NAME* holding the answer's text as it streams in, in `rillbuf-source-mode':
;; OpenUI Lang with font-lock. C-x b moves between the two as between any
;; buffers; `s' in the answer and C-c C-c in the source jump directly.

;;; Code:

(defvar-local rillbuf-source--answer nil
  "The rendered answer buffer this source buffer belongs to.")

(defconst rillbuf-source-font-lock-keywords
  `((,(rx line-start (group (? "$") (any "a-zA-Z_") (* (any "a-zA-Z0-9_")))
          (* blank) "=" (not (any "=")))
     1 font-lock-variable-name-face)
    (,(rx "@" (any "a-zA-Z_") (* (any "a-zA-Z0-9_")))
     . font-lock-builtin-face)
    (,(rx symbol-start (or "Query" "Mutation" "Action") symbol-end)
     . font-lock-keyword-face)
    (,(rx symbol-start (any "A-Z") (* (any "a-zA-Z0-9_")) (* blank) "(")
     0 font-lock-type-face)
    (,(rx "$" (any "a-zA-Z_") (* (any "a-zA-Z0-9_")))
     . font-lock-variable-name-face)
    (,(rx symbol-start (or "true" "false" "null") symbol-end)
     . font-lock-constant-face))
  "Highlighting for OpenUI Lang: names, components, @functions, $state.")

(defvar rillbuf-source-mode-syntax-table
  (let ((table (make-syntax-table)))
    (modify-syntax-entry ?\" "\"" table)
    (modify-syntax-entry ?' "\"" table)
    (modify-syntax-entry ?\\ "\\" table)
    ;; `//' and `#' start comments that end at the newline.
    (modify-syntax-entry ?/ ". 12" table)
    (modify-syntax-entry ?# "<" table)
    (modify-syntax-entry ?\n ">" table)
    (modify-syntax-entry ?$ "_" table)
    (modify-syntax-entry ?@ "_" table)
    (modify-syntax-entry ?_ "_" table)
    table)
  "Syntax table of `rillbuf-source-mode'.")

(defvar rillbuf-source-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'rillbuf-source-show-answer)
    map)
  "Keymap of `rillbuf-source-mode'.")

(define-derived-mode rillbuf-source-mode prog-mode "OpenUI-Lang"
  "Major mode for the raw OpenUI Lang of a rillbuf answer.
The text arrives as the answer streams; the buffer is read-only.

\\{rillbuf-source-mode-map}"
  (setq-local font-lock-defaults '(rillbuf-source-font-lock-keywords))
  (setq-local comment-start "// ")
  (setq-local comment-start-skip "\\(?://+\\|#+\\)\\s-*")
  (setq buffer-read-only t))

(defun rillbuf-source-buffer-for (answer)
  "The source buffer of ANSWER buffer, created when missing."
  (let* ((name (replace-regexp-in-string "\\`\\*rillbuf: " "*rillbuf-source: "
                                         (buffer-name answer)))
         (buffer (get-buffer name)))
    (unless (buffer-live-p buffer)
      (setq buffer (get-buffer-create name))
      (with-current-buffer buffer
        (rillbuf-source-mode)
        (setq rillbuf-source--answer answer)))
    buffer))

(defun rillbuf-source-reset (buffer)
  "Empty source BUFFER for a new answer."
  (with-current-buffer buffer
    (let ((inhibit-read-only t)) (erase-buffer))))

(defun rillbuf-source-append (buffer text)
  "Add TEXT at the end of source BUFFER, keeping point where it is."
  (with-current-buffer buffer
    (let ((inhibit-read-only t))
      (save-excursion (goto-char (point-max)) (insert text))
      (set-buffer-modified-p nil))))

(defun rillbuf-source-set (buffer text)
  "Make source BUFFER hold exactly TEXT, unless it already does."
  (with-current-buffer buffer
    (unless (equal (buffer-substring-no-properties (point-min) (point-max)) text)
      (let ((inhibit-read-only t))
        (save-excursion (erase-buffer) (insert text))
        (set-buffer-modified-p nil)))))

(defun rillbuf-source-show-answer ()
  "Switch to the rendered answer of this source buffer."
  (interactive)
  (if (buffer-live-p rillbuf-source--answer)
      (pop-to-buffer-same-window rillbuf-source--answer)
    (user-error "The rendered answer of this source is gone")))

(provide 'rillbuf-source)
;;; rillbuf-source.el ends here
