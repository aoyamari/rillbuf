;;; rillbuf-content.el --- Text, callouts, tags, lists  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Content components: TextContent, InlineHeader, Callout, TextCallout, Tag,
;; TagBlock, ListBlock and ListItem.  Text is filled to the available width;
;; faces inherit from standard Emacs faces (bold, shadow, success, warning,
;; error), so themes apply.

;;; Code:

(require 'rillbuf-buttons)
(require 'rillbuf-display)
(require 'rillbuf-markdown)
(require 'rillbuf-render)
(require 'seq)

(rillbuf-define-component "TextContent" (node ctx)
  "Text filled to the width, with its Markdown drawn (see `rillbuf-markdown').
Size \"small\" is dimmed, the \"heavy\" sizes are bold, and the \"large\" sizes
are taller in graphical frames."
  (let ((face (pcase (rillbuf-prop node 'size)
                ("small" 'rillbuf-subtle)
                ("small-heavy" 'bold)
                ((or "large" "large-heavy") 'rillbuf-large)
                (_ nil)))
        (text (rillbuf-text (rillbuf-prop node 'text))))
    (list (rillbuf-block (rillbuf-node-key node)
                         (rillbuf-wrap (rillbuf-markdown
                                        (if face (propertize text 'face face) text))
                                       (rillbuf-ctx-width ctx))
                         ctx))))

(rillbuf-define-component "InlineHeader" (node ctx)
  "A bold heading with its description dimmed under it."
  (let ((width (rillbuf-ctx-width ctx))
        (heading (rillbuf-text (rillbuf-prop node 'heading)))
        (description (rillbuf-text (rillbuf-prop node 'description))))
    (list (rillbuf-block (rillbuf-node-key node)
                         (append (rillbuf-wrap (propertize heading 'face 'rillbuf-heading) width)
                                 (unless (string-empty-p description)
                                   (rillbuf-wrap (propertize description 'face 'rillbuf-subtle)
                                                 width)))
                         ctx))))

(defun rillbuf--callout-style (variant)
  "The (ICON . FACE) of callout VARIANT."
  (pcase variant
    ("info" '("ℹ" . rillbuf-info))
    ("warning" '("⚠" . warning))
    ((or "error" "danger") '("✖" . error))
    ("success" '("✔" . success))
    (_ '("•" . rillbuf-subtle))))

(defun rillbuf--callout-block (node ctx variant title description)
  "A block for NODE: a bar and icon in VARIANT's face, TITLE, DESCRIPTION."
  (let* ((style (rillbuf--callout-style variant))
         (face (cdr style))
         (bar (propertize "▎ " 'face face))
         (width (- (rillbuf-ctx-width ctx) 2))
         (icon (propertize (car style) 'face (list 'bold face))))
    ;; Nothing to say: no empty bar.
    (unless (and (string-empty-p title) (string-empty-p description))
      (list (rillbuf-block
             (rillbuf-node-key node)
             (mapcar (lambda (line) (concat bar line))
                     (if (string-empty-p title)
                         ;; No title: the icon leads the description.
                         (rillbuf-wrap (concat icon " " description) width)
                       (append (rillbuf-wrap (concat icon " "
                                                     (propertize title 'face (list 'bold face)))
                                             width)
                               (unless (string-empty-p description)
                                 (rillbuf-wrap description width)))))
             ctx)))))

(rillbuf-define-component "Callout" (node ctx)
  "A banner: a colored bar, an icon by variant, a bold title, a description.
With a $binding for visible, it shows only while the bound value is true."
  (let* ((raw (rillbuf-prop-raw node 'visible))
         (bound (and (consp raw) (consp (car raw)) (assq '$binding raw)))
         (value (rillbuf-prop node 'visible)))
    ;; As react-ui: only a binding can hide a Callout.
    (when (or (not bound) (eq value t) (equal value "true"))
      (rillbuf--callout-block node ctx (rillbuf-prop node 'variant)
                              (rillbuf-text (rillbuf-prop node 'title))
                              (rillbuf-text (rillbuf-prop node 'description))))))

(rillbuf-define-component "TextCallout" (node ctx)
  "A callout with an optional title and description.
Its variants include \"danger\"."
  (rillbuf--callout-block node ctx (rillbuf-prop node 'variant)
                          (rillbuf-text (rillbuf-prop node 'title))
                          (rillbuf-text (rillbuf-prop node 'description))))

(defun rillbuf-tag-string (text variant)
  "TEXT as a tag in VARIANT's colors: a chip of reversed color."
  (propertize (concat " " text " ")
              'face (pcase variant
                      ("info" 'rillbuf-tag-info)
                      ("success" 'rillbuf-tag-success)
                      ("warning" 'rillbuf-tag-warning)
                      ("danger" 'rillbuf-tag-danger)
                      (_ 'rillbuf-tag))))

(rillbuf-define-component "Tag" (node ctx)
  "A colored chip; the variant (success, warning, danger, info) picks it.
An Icon in the tag comes before its text."
  (let ((icon (rillbuf-prop node 'icon))
        (text (rillbuf-text (rillbuf-prop node 'text))))
    (list (rillbuf-block (rillbuf-node-key node)
                         (list (rillbuf-tag-string
                                (if (and (rillbuf-node-p icon)
                                         (equal (rillbuf-node-type icon) "Icon"))
                                    (concat (rillbuf-icon-string
                                             (rillbuf-text (rillbuf-prop icon 'name)))
                                            " " text)
                                  text)
                                (rillbuf-prop node 'variant)))
                         ctx))))

(rillbuf-define-component "TagBlock" (node ctx)
  "Neutral tags in a row, wrapped to the width."
  (list (rillbuf-block (rillbuf-node-key node)
                       (rillbuf-flow (mapcar (lambda (tag)
                                               (rillbuf-tag-string (rillbuf-text tag) nil))
                                             (rillbuf-children (rillbuf-prop node 'tags)))
                                     (rillbuf-ctx-width ctx))
                       ctx)))

(defun rillbuf--list-item-lines (node marker width streaming)
  "The lines of ListItem NODE after MARKER, WIDTH columns wide.
With an action, the title is a button and the action label sits at the right.
While STREAMING, the buttons are drawn inactive."
  (let* ((key (rillbuf-node-key node))
         (action (rillbuf-prop node 'action))
         (title (rillbuf-text (rillbuf-prop node 'title)))
         (subtitle (rillbuf-text (rillbuf-prop node 'subtitle)))
         (label (rillbuf-text (rillbuf-prop node 'actionLabel)))
         (help (and action (rillbuf-action-summary action)))
         (indent (make-string (string-width marker) ?\s))
         (title (if action
                    (rillbuf-button title key :face 'rillbuf-heading :help help :disabled streaming)
                  (propertize title 'face 'rillbuf-heading)))
         (button (and action (not (string-empty-p label))
                      (rillbuf-button (rillbuf-button-label label) key :help help
                                      :disabled streaming)))
         (text-width (- width (string-width marker)
                        (if button (1+ (string-width button)) 0)))
         (title-lines (rillbuf-wrap title (max 1 text-width)))
         (first (concat marker (car title-lines))))
    (append
     (list (if button
               (concat (rillbuf-pad first (- width (string-width button))) button)
             first))
     (mapcar (lambda (l) (concat indent l)) (cdr title-lines))
     (unless (string-empty-p subtitle)
       (mapcar (lambda (l) (concat indent l))
               (rillbuf-wrap (propertize subtitle 'face 'rillbuf-subtle)
                             (- width (string-width marker))))))))

(rillbuf-define-component "ListBlock" (node ctx)
  "A numbered list (bullets when variant is \"image\"); one block per item.
An item with an action is a button: RET on its title runs it."
  (let* ((items (seq-filter #'rillbuf-node-p (rillbuf-children (rillbuf-prop node 'items))))
         (numbered (not (equal (rillbuf-prop node 'variant) "image")))
         (digits (length (number-to-string (length items))))
         (width (rillbuf-ctx-width ctx))
         (n 0))
    (mapcar (lambda (item)
              (setq n (1+ n))
              (let ((marker (if numbered
                                (concat (rillbuf-pad-left (number-to-string n) digits) ". ")
                              "• ")))
                (rillbuf-block (rillbuf-node-key item)
                               (rillbuf--list-item-lines
                                item (propertize marker 'face 'rillbuf-subtle)
                                width (rillbuf-ctx-streaming ctx))
                               ctx)))
            items)))

(rillbuf-define-component "ListItem" (node ctx)
  "A list item outside a ListBlock: a bullet, the title, the subtitle under it."
  (list (rillbuf-block (rillbuf-node-key node)
                       (rillbuf--list-item-lines node (propertize "• " 'face 'rillbuf-subtle)
                                                 (rillbuf-ctx-width ctx)
                                                 (rillbuf-ctx-streaming ctx))
                       ctx)))

(provide 'rillbuf-content)
;;; rillbuf-content.el ends here
