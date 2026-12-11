;;; rillbuf-markdown.el --- Markdown in text  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; TextContent "supports markdown" (the library says so, and models use it).
;; This draws the common part with faces: **bold**, *italic*, `code`,
;; [links](url) as buttons that open with `rillbuf-open-url-function',
;; # headings and - bullets.  Anything else stays as written.

;;; Code:

(require 'button)
(require 'rillbuf-render)

(defface rillbuf-code '((t :inherit font-lock-constant-face))
  "Inline code in text."
  :group 'rillbuf-faces)

(define-button-type 'rillbuf-link
  'action #'rillbuf--open-link
  'follow-link t
  'face 'link
  'mouse-face 'highlight)

(defun rillbuf--open-link (button)
  "Open the URL of link BUTTON."
  (funcall rillbuf-open-url-function (button-get button 'rillbuf-url)))

(defun rillbuf--md-literal-p (pos)
  "Non-nil when POS is inside inline code, where Markdown is not read."
  (get-text-property pos 'rillbuf-md-code))

(defun rillbuf--md-replace (regexp face &optional extra)
  "Replace each match of REGEXP outside code by its first group, with FACE.
EXTRA, when non-nil, is a function called with the start and end of the
replacement, to add more properties."
  (goto-char (point-min))
  (while (re-search-forward regexp nil t)
    (let ((beg (match-beginning 0))
          (inner (match-string 1)))
      (unless (rillbuf--md-literal-p beg)
        (let ((data (match-data)))
          (delete-region beg (match-end 0))
          (goto-char beg)
          (insert inner)
          (when face (add-face-text-property beg (point) face t))
          (when extra
            (save-match-data
              (set-match-data data)
              (funcall extra beg (point)))))))))

(defun rillbuf-markdown (text)
  "TEXT with its common Markdown drawn with faces and buttons."
  (if (not (string-match-p "[*_`#\\[-]" text))
      text
    (with-temp-buffer
      (insert text)
      ;; Code first: its insides are left as written.
      (rillbuf--md-replace "`\\([^`\n]+\\)`" 'rillbuf-code
                           (lambda (beg end)
                             (put-text-property beg end 'rillbuf-md-code t)))
      ;; Links: keep the label, open the URL.
      (goto-char (point-min))
      (while (re-search-forward "\\[\\([^]\n]+\\)\\](\\([^) \n]+\\))" nil t)
        (let ((beg (match-beginning 0))
              (label (match-string 1))
              (url (match-string-no-properties 2)))
          (unless (rillbuf--md-literal-p beg)
            (delete-region beg (match-end 0))
            (goto-char beg)
            (insert label)
            (make-text-button beg (point) 'type 'rillbuf-link 'rillbuf-url url
                              'help-echo (concat "RET: open " url)))))
      ;; Line starts: headings in bold, bullets as •.
      (goto-char (point-min))
      (while (re-search-forward "^\\([ \t]*\\)[-*+] " nil t)
        (unless (rillbuf--md-literal-p (match-beginning 0))
          (replace-match "\\1• " t)))
      (rillbuf--md-replace "^#+ +\\(.*\\)$" 'rillbuf-heading)
      (rillbuf--md-replace "\\*\\*\\(.+?\\)\\*\\*" 'bold)
      (rillbuf--md-replace "__\\(.+?\\)__" 'bold)
      (rillbuf--md-replace "\\*\\([^* \n]\\(?:[^*\n]*[^* \n]\\)?\\)\\*" 'italic)
      (remove-text-properties (point-min) (point-max) '(rillbuf-md-code nil))
      (buffer-string))))

(provide 'rillbuf-markdown)
;;; rillbuf-markdown.el ends here
