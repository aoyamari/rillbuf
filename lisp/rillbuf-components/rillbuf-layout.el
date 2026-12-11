;;; rillbuf-layout.el --- Stack, Card, CardHeader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Layout components.  A column Stack hands its children's blocks up unchanged,
;; so each child keeps its own region in the buffer.  A row Stack draws its
;; children side by side into one block.  A Card draws a box with Unicode lines
;; and folds like an Org heading.

;;; Code:

(require 'rillbuf-render)

(rillbuf-define-component "Stack" (node ctx)
  "Children one under the other, or side by side when direction is \"row\".
In a row, content-sized children keep their width and the others share the
rest; a row that does not fit wraps into a grid."
  (let ((key (rillbuf-node-key node))
        (children (rillbuf-children (rillbuf-prop node 'children)))
        (gap (rillbuf-prop node 'gap)))
    (if (equal (rillbuf-prop node 'direction) "row")
        (when children
          (list (rillbuf-block key (rillbuf-row-lines children ctx (rillbuf-gap-columns gap))
                               ctx)))
      (rillbuf-render-column key children ctx gap))))

(defun rillbuf--card-rule (width left right &optional mark)
  "A card border WIDTH columns wide: LEFT, MARK, a line of ─, then RIGHT.
The border face goes under MARK's own face."
  (let ((mark (or mark "")))
    (rillbuf-face (concat left mark
                          (make-string (max 0 (- width 2 (string-width mark))) ?─)
                          right)
                  'rillbuf-border)))

(defun rillbuf--card-header-p (value)
  "Non-nil when VALUE is a CardHeader node."
  (and (rillbuf-node-p value) (equal (rillbuf-node-type value) "CardHeader")))

(defun rillbuf--card-body (key children ctx gap row)
  "The blocks of a card's CHILDREN in CTX; side by side when ROW is non-nil.
KEY is the card's key, GAP its gap name."
  (if row
      (when children
        (list (rillbuf-block (concat key "#row")
                             (rillbuf-row-lines children ctx (rillbuf-gap-columns gap))
                             ctx)))
    (rillbuf-render-column key children ctx gap)))

(rillbuf-define-component "Card" (node ctx)
  "A box drawn with Unicode lines around the children.
TAB on a card folds its body, as on an Org heading: a first CardHeader stays
visible and the arrow in the top border turns from ▾ to ▸.  Variant \"sunk\"
uses square corners and \"clear\" draws no box.  Cards in a row do not fold."
  (let* ((key (rillbuf-node-key node))
         (children (rillbuf-children (rillbuf-prop node 'children)))
         (variant (rillbuf-prop node 'variant))
         (gap (rillbuf-prop node 'gap))
         (row (equal (rillbuf-prop node 'direction) "row")))
    (if (equal variant "clear")
        (rillbuf--card-body key children ctx gap row)
      (let* ((width (rillbuf-ctx-width ctx))
             (sunk (equal variant "sunk"))
             (foldable (and children (not (rillbuf-ctx-inline ctx))))
             (folded (and foldable (rillbuf-folded-p key)))
             (border (lambda (s) (propertize s 'face 'rillbuf-border)))
             (height (rillbuf-ctx-height ctx))
             (outer (if foldable (rillbuf-ctx-derive ctx :section key) ctx))
             (inner (rillbuf-ctx-derive
                     outer :width (- width 4) :height nil
                     :prefix (concat (rillbuf-ctx-prefix ctx) (funcall border "│ "))
                     :suffix (concat (funcall border " │") (rillbuf-ctx-suffix ctx))))
             (header (and (rillbuf--card-header-p (car children)) (car children)))
             (body (if header (cdr children) children))
             (body-ctx (if foldable
                           (rillbuf-ctx-derive inner :folds (cons (rillbuf-fold-symbol key)
                                                                  (rillbuf-ctx-folds inner)))
                         inner))
             (mark (cond ((not foldable) nil)
                         (folded (propertize "▸" 'face 'rillbuf-fold-indicator
                                             'help-echo "TAB: unfold"))
                         (t (propertize "▾" 'face 'rillbuf-fold-indicator
                                        'help-echo "TAB: fold")))))
        (let* ((inside (append (when header (rillbuf-render-node header inner))
                               (rillbuf--card-body key body body-ctx gap row)))
               (lines (apply #'+ (mapcar (lambda (b) (cl-count ?\n (cdr b))) inside)))
               (fill (and height (- height lines 2))))
          ;; In a row, a card stretches to the tallest card beside it.
          (when (and fill (> fill 0))
            (setq inside (append inside (list (rillbuf-block (concat key "#fill")
                                                             (make-list fill "") body-ctx)))))
        (append
         (list (rillbuf-block (concat key "#top")
                              (list (rillbuf--card-rule width (if sunk "┌" "╭") (if sunk "┐" "╮")
                                                        mark))
                              outer))
         inside
         (list (rillbuf-block (concat key "#bottom")
                              (list (rillbuf--card-rule width (if sunk "└" "╰") (if sunk "┘" "╯")
                                                        (when folded "─ ⋯ ")))
                              outer))))))))

(rillbuf-define-component "CardHeader" (node ctx)
  "The title in bold, and the subtitle dimmed, right-aligned when it fits."
  (let* ((width (rillbuf-ctx-width ctx))
         (title (propertize (rillbuf-text (rillbuf-prop node 'title)) 'face 'rillbuf-heading))
         (subtitle (propertize (rillbuf-text (rillbuf-prop node 'subtitle)) 'face 'rillbuf-subtle))
         (room (- width (string-width title) (string-width subtitle))))
    (list (rillbuf-block
           (rillbuf-node-key node)
           (cond ((string-empty-p subtitle) (rillbuf-wrap title width))
                 ((string-empty-p title) (rillbuf-wrap subtitle width))
                 ((>= room 2) (list (concat title (make-string room ?\s) subtitle)))
                 (t (append (rillbuf-wrap title width) (rillbuf-wrap subtitle width))))
           ctx))))

(rillbuf-define-component "Separator" (node ctx)
  "A rule across the width; a bar when orientation is \"vertical\"."
  (list (rillbuf-block (rillbuf-node-key node)
                       (list (propertize (if (equal (rillbuf-prop node 'orientation) "vertical")
                                             "│"
                                           (make-string (rillbuf-ctx-width ctx) ?─))
                                         'face 'rillbuf-border))
                       ctx)))

(provide 'rillbuf-layout)
;;; rillbuf-layout.el ends here
