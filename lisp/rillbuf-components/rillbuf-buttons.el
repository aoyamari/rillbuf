;;; rillbuf-buttons.el --- Button and Buttons  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Buttons are button.el text buttons: RET or mouse-1 runs them, n and p
;; move between them, and the action shows in the echo area.  Like Customize,
;; they get brackets on terminals and a raised box in graphical frames.  While
;; the answer streams they are drawn inactive: the runtime would not run them
;; yet.

;;; Code:

(require 'rillbuf-render)

(defcustom rillbuf-button-brackets 'terminal
  "When to draw brackets around button labels.
`terminal' draws them where faces cannot draw a box, as Customize does;
t always; nil never."
  :type '(choice (const :tag "On terminals" terminal) (const :tag "Always" t)
                 (const :tag "Never" nil))
  :group 'rillbuf)

(defun rillbuf-button-label (label &optional face)
  "LABEL dressed as a button, per `rillbuf-button-brackets'.
That is \"[LABEL]\" or \" LABEL \".
FACE nil means a regular button; a link-like FACE never gets brackets."
  (if (and (not (eq face 'rillbuf-button-tertiary))
           (pcase rillbuf-button-brackets
             ('terminal (not (display-graphic-p)))
             (x x)))
      (concat "[" label "]")
    (concat " " label " ")))

(defun rillbuf-button-string (node ctx)
  "Button NODE as a text button, inactive while CTX is streaming."
  (let* ((label (rillbuf-text (rillbuf-prop node 'label)))
         (action (rillbuf-prop node 'action))
         (face (cond ((equal (rillbuf-prop node 'type) "destructive") 'rillbuf-button-destructive)
                     ((equal (rillbuf-prop node 'variant) "primary") 'rillbuf-button-primary)
                     ((equal (rillbuf-prop node 'variant) "tertiary") 'rillbuf-button-tertiary)
                     (t 'rillbuf-button))))
    (rillbuf-button (rillbuf-button-label label face) (rillbuf-node-key node)
                    :face face
                    :disabled (rillbuf-ctx-streaming ctx)
                    :help (concat "RET: "
                                  (or (rillbuf-action-summary action)
                                      (format "ToAssistant %s" label))))))

(rillbuf-define-component "Button" (node ctx)
  "A text button; RET or mouse-1 runs its action.
Variant \"primary\" is bold, \"tertiary\" looks like a link, and type
\"destructive\" uses the error face."
  (list (rillbuf-block (rillbuf-node-key node) (list (rillbuf-button-string node ctx)) ctx)))

(rillbuf-define-component "Buttons" (node ctx)
  "Buttons in a row, wrapped to the width; one per line for \"column\"."
  (let ((buttons (mapcar (lambda (b) (if (rillbuf-node-p b)
                                         (if (equal (rillbuf-node-type b) "Button")
                                             (rillbuf-button-string b ctx)
                                           (string-join (rillbuf-render-lines
                                                         b (rillbuf-ctx-width ctx) ctx)
                                                        " "))
                                       (rillbuf-text b)))
                         (rillbuf-children (rillbuf-prop node 'buttons)))))
    (when buttons
      (list (rillbuf-block (rillbuf-node-key node)
                           (if (equal (rillbuf-prop node 'direction) "column")
                               buttons
                             (rillbuf-flow buttons (rillbuf-ctx-width ctx) "  "))
                           ctx)))))

(provide 'rillbuf-buttons)
;;; rillbuf-buttons.el ends here
