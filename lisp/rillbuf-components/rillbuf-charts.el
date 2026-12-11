;;; rillbuf-charts.el --- Charts drawn with Unicode blocks  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; BarChart, HorizontalBarChart, LineChart, PieChart and Series, drawn with
;; block characters so they read in any terminal.  A chart with one series
;; draws bars to an eighth of a character; with more, each series has its own
;; shade (█ ▓ ▒ ░) as well as its own face, so the chart still reads without
;; colors.  The faces inherit from font-lock faces, so the theme colors them.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'rillbuf-render)

(defface rillbuf-chart-1 '((t :inherit font-lock-keyword-face)) "Chart series 1."
  :group 'rillbuf-faces)
(defface rillbuf-chart-2 '((t :inherit font-lock-string-face)) "Chart series 2."
  :group 'rillbuf-faces)
(defface rillbuf-chart-3 '((t :inherit font-lock-function-name-face)) "Chart series 3."
  :group 'rillbuf-faces)
(defface rillbuf-chart-4 '((t :inherit font-lock-constant-face)) "Chart series 4."
  :group 'rillbuf-faces)
(defface rillbuf-chart-5 '((t :inherit font-lock-type-face)) "Chart series 5."
  :group 'rillbuf-faces)
(defface rillbuf-chart-6 '((t :inherit font-lock-variable-name-face)) "Chart series 6."
  :group 'rillbuf-faces)

(defconst rillbuf--shades ["█" "▓" "▒" "░"]
  "The fill of each series when a chart has several.")

(defconst rillbuf--eighths-across " ▏▎▍▌▋▊▉"
  "Left parts of a cell, in eighths: for horizontal bars.")

(defconst rillbuf--eighths-up " ▁▂▃▄▅▆▇"
  "Bottom parts of a cell, in eighths: for vertical bars.")

(defconst rillbuf--line-marks ["●" "○" "◆" "×" "▲" "■"]
  "The point mark of each line in a LineChart.")

(defun rillbuf--series-face (i)
  "The face of series I, counted from 0."
  (intern (format "rillbuf-chart-%d" (1+ (mod i 6)))))

(defun rillbuf--shade (i)
  "The fill of series I, counted from 0, with its face."
  (propertize (aref rillbuf--shades (mod i (length rillbuf--shades)))
              'face (rillbuf--series-face i)))

;;;; Data

(defun rillbuf--numbers (value)
  "VALUE as a list of numbers, nil where a value is missing (null)."
  (mapcar (lambda (v) (and (numberp v) v))
          (cond ((vectorp value) (append value nil))
                (value (list value)))))

(defun rillbuf--chart-series (node)
  "The series of chart NODE: a list of (CATEGORY . VALUES)."
  (delq nil (mapcar (lambda (s)
                      (when (rillbuf-node-p s)
                        (cons (rillbuf-text (rillbuf-prop s 'category))
                              (rillbuf--numbers (rillbuf-prop s 'values)))))
                    (rillbuf-children (rillbuf-prop node 'series)))))

(defun rillbuf--chart-labels (node)
  "The category labels of chart NODE, as strings."
  (mapcar #'rillbuf-text (rillbuf-children (rillbuf-prop node 'labels))))

(defun rillbuf--short-number (n)
  "N as short text: 1234567 is 1.2M and 12345 is 12.3k."
  (let ((a (abs n)))
    (cond ((>= a 1e9) (format "%sB" (rillbuf--format-number (/ (fround (/ n 1e8)) 10))))
          ((>= a 1e6) (format "%sM" (rillbuf--format-number (/ (fround (/ n 1e5)) 10))))
          ((>= a 1e4) (format "%sk" (rillbuf--format-number (/ (fround (/ n 1e2)) 10))))
          ((and (floatp n) (>= a 10)) (rillbuf--format-number (fround n)))
          ((floatp n) (rillbuf--format-number (/ (fround (* n 100)) 100)))
          (t (rillbuf--format-number n)))))

(defun rillbuf--legend (series width)
  "Lines naming each of SERIES with its fill, WIDTH wide; nil for one series."
  (when (cdr series)
    (let ((i -1))
      (rillbuf-flow (mapcar (lambda (s) (setq i (1+ i))
                              (concat (rillbuf--shade i) " " (car s)))
                            series)
                    width "  "))))

(defun rillbuf--axis-title (text width)
  "Lines of axis title TEXT, dimmed, WIDTH wide; nil when empty."
  (unless (string-empty-p text)
    (rillbuf-wrap (propertize text 'face 'rillbuf-subtle) width)))

;;;; Bars

(defun rillbuf--bar-across (value scale width i single)
  "A horizontal bar for VALUE, SCALE columns per unit, at most WIDTH columns.
Series I; SINGLE draws eighths of a cell."
  (let ((cells (* (max 0 (or value 0)) scale)))
    (if single
        (let* ((eighths (min (* width 8) (round (* cells 8))))
               (whole (/ eighths 8))
               (part (% eighths 8)))
          (propertize (concat (make-string whole ?█)
                              (if (> part 0) (string (aref rillbuf--eighths-across part)) ""))
                      'face (rillbuf--series-face i)))
      (let ((n (min width (if (and value (> value 0)) (max 1 (round cells)) 0))))
        (apply #'concat (make-list n (rillbuf--shade i)))))))

(defun rillbuf--hbar-lines (labels series stacked width)
  "Lines of a horizontal bar chart of SERIES over LABELS, WIDTH wide.
STACKED puts each label's series end to end."
  (let* ((single (not (cdr series)))
         (label-width (min (max 1 (/ width 3)) (rillbuf--lines-width labels)))
         (totals (cl-loop for k below (length labels)
                          collect (cl-loop for s in series sum (max 0 (or (nth k (cdr s)) 0)))))
         (values (if stacked totals
                   (cl-loop for s in series append (delq nil (copy-sequence (cdr s))))))
         (top (apply #'max 0 values))
         (value-width (apply #'max 1 (mapcar (lambda (v) (string-width (rillbuf--short-number v)))
                                             values)))
         (room (max 1 (- width label-width 3 value-width)))
         (scale (if (> top 0) (/ (float room) top) 0))
         (axis (propertize "│" 'face 'rillbuf-border))
         lines)
    (cl-loop
     for label in labels for k from 0
     do (if stacked
            (push (concat (rillbuf-pad label label-width) " " axis
                          (let ((bars (cl-loop for s in series for i from 0
                                               concat (rillbuf--bar-across (nth k (cdr s)) scale
                                                                           room i single))))
                            (concat bars " " (propertize (rillbuf--short-number (nth k totals))
                                                         'face 'rillbuf-subtle))))
                  lines)
          (cl-loop for s in series for i from 0
                   for v = (nth k (cdr s))
                   do (push (concat (rillbuf-pad (if (= i 0) label "") label-width) " " axis
                                    (rillbuf--bar-across v scale room i single)
                                    (if v (concat " " (propertize (rillbuf--short-number v)
                                                                  'face 'rillbuf-subtle))
                                      ""))
                            lines))))
    (nreverse lines)))

(defun rillbuf--bar-up (units row i single)
  "One cell of a vertical bar UNITS eighths tall, at ROW from the bottom.
Series I; SINGLE draws eighths of a cell."
  (let ((above (- units (* row 8))))
    (cond ((<= above 0) " ")
          ((>= above 8) (if single (propertize "█" 'face (rillbuf--series-face i)) (rillbuf--shade i)))
          (single (propertize (string (aref rillbuf--eighths-up above))
                              'face (rillbuf--series-face i)))
          ;; Shades cannot be cut in eighths: round to a cell.
          ((>= above 4) (rillbuf--shade i))
          (t " "))))

(defun rillbuf--chart-height (node)
  "Rows for the plot of chart NODE: its height prop in pixels, roughly."
  (let ((h (rillbuf-prop node 'height)))
    (if (numberp h) (max 4 (min 16 (round h 30))) 8)))

(defun rillbuf--vbar-lines (labels series stacked width height)
  "Lines of a vertical bar chart of SERIES over LABELS, WIDTH wide, HEIGHT rows.
Nil when the bars do not fit across."
  (let* ((single (not (cdr series)))
         (n-series (length series))
         (bar-width (if (or stacked single) 2 n-series))
         (totals (cl-loop for k below (length labels)
                          collect (cl-loop for s in series sum (max 0 (or (nth k (cdr s)) 0)))))
         (top (apply #'max 0 (if stacked totals
                               (cl-loop for s in series append (delq nil (copy-sequence (cdr s)))))))
         (axis-width (max (string-width (rillbuf--short-number top)) 1))
         (group (max bar-width (min 8 (rillbuf--lines-width labels))))
         (n (length labels))
         (needed (+ axis-width 2 (* n (1+ group)))))
    (when (and (> n 0) (<= needed width))
      (let* ((units-of (lambda (v) (if (and v (> top 0)) (round (* 8 height (max 0 v)) top) 0)))
             (border (lambda (s) (propertize s 'face 'rillbuf-border)))
             lines)
        (dotimes (r height)
          (let ((row (- height 1 r)))
            (push (concat
                   (rillbuf-pad-left (cond ((= r 0) (rillbuf--short-number top))
                                           ((= row 0) "0")
                                           (t ""))
                                     axis-width)
                   " " (funcall border (if (or (= r 0) (= row 0)) "┤" "│"))
                   (cl-loop
                    for k below n
                    concat
                    (let ((cells
                           (cond
                            (single
                             (let ((c (rillbuf--bar-up (funcall units-of (nth k (cdr (car series))))
                                                       row 0 t)))
                               (concat c c)))
                            (stacked
                             ;; The cell goes to the series that covers its middle.
                             (let ((mid (+ (* row 8) 4)) (base 0) (cell " "))
                               (cl-loop for s in series for i from 0
                                        for u = (funcall units-of (nth k (cdr s)))
                                        do (when (and (<= base mid) (< mid (+ base u)))
                                             (setq cell (rillbuf--shade i)))
                                        do (setq base (+ base u)))
                               (concat cell cell)))
                            (t (cl-loop for s in series for i from 0
                                        concat (rillbuf--bar-up (funcall units-of (nth k (cdr s)))
                                                                row i nil))))))
                      (concat " " (rillbuf-pad cells group)))))
                  lines)))
        (push (concat (make-string axis-width ?\s) " "
                      (funcall border (concat "└" (make-string (* n (1+ group)) ?─))))
              lines)
        (push (concat (make-string (+ axis-width 2) ?\s)
                      (mapconcat (lambda (l) (concat " " (rillbuf-pad l group))) labels ""))
              lines)
        (mapcar #'string-trim-right (nreverse lines))))))

(defun rillbuf--bar-chart (node ctx vertical)
  "The blocks of bar chart NODE in CTX; VERTICAL bars when they fit."
  (let* ((key (rillbuf-node-key node))
         (width (rillbuf-ctx-width ctx))
         (labels (rillbuf--chart-labels node))
         (series (rillbuf--chart-series node))
         (stacked (equal (rillbuf-prop node 'variant) "stacked"))
         (plot (and labels series
                    (or (and vertical (rillbuf--vbar-lines labels series stacked width
                                                           (rillbuf--chart-height node)))
                        (rillbuf--hbar-lines labels series stacked width)))))
    (list (rillbuf-block key
                         (append (rillbuf--axis-title (rillbuf-text (rillbuf-prop node 'yLabel)) width)
                                 (or plot (list (propertize "(no data)" 'face 'rillbuf-subtle)))
                                 (rillbuf--axis-title (rillbuf-text (rillbuf-prop node 'xLabel)) width)
                                 (rillbuf--legend series width))
                         ctx))))

(rillbuf-define-component "BarChart" (node ctx)
  "Vertical bars of block characters, with the scale on the left.
When the bars do not fit across the window, they are drawn across instead."
  (rillbuf--bar-chart node ctx t))

(rillbuf-define-component "HorizontalBarChart" (node ctx)
  "Bars across, each with its label on the left and its value at the end."
  (rillbuf--bar-chart node ctx nil))

;;;; Lines

(defun rillbuf--line-lines (labels series width height)
  "Lines of a line chart of SERIES over LABELS, WIDTH wide, HEIGHT rows."
  (let* ((values (cl-loop for s in series append (delq nil (copy-sequence (cdr s)))))
         ;; A trend reads better on the range of its values than from zero.
         (low (if values (apply #'min values) 0))
         (high (if values (apply #'max values) 0))
         (span (if (= high low) 1 (- high low)))
         (axis-width (max (string-width (rillbuf--short-number high))
                          (string-width (rillbuf--short-number low))))
         (plot-width (max 2 (- width axis-width 2)))
         (n (length labels))
         (x-of (lambda (k) (if (<= n 1) 0 (round (* k (1- plot-width)) (1- n)))))
         (y-of (lambda (v) (round (* (- v low) (1- height)) span)))
         (grid (make-vector height nil)))
    (dotimes (r height) (aset grid r (make-vector plot-width nil)))
    (cl-flet ((plot (x y s)
                (when (and (>= x 0) (< x plot-width) (>= y 0) (< y height))
                  (aset (aref grid y) x s))))
      ;; Dots between points first, so the points draw over them.
      (cl-loop
       for s in series for i from 0
       do (cl-loop for k from 0 below (1- n)
                   for a = (nth k (cdr s)) for b = (nth (1+ k) (cdr s))
                   when (and a b)
                   do (let ((x0 (funcall x-of k)) (x1 (funcall x-of (1+ k)))
                            (y0 (funcall y-of a)) (y1 (funcall y-of b)))
                        (cl-loop for x from (1+ x0) below x1
                                 do (plot x (round (+ y0 (* (- y1 y0) (/ (float (- x x0)) (- x1 x0)))))
                                          (propertize "·" 'face (rillbuf--series-face i)))))))
      (cl-loop
       for s in series for i from 0
       do (cl-loop for v in (cdr s) for k from 0 below n
                   when v
                   do (plot (funcall x-of k) (funcall y-of v)
                            (propertize (aref rillbuf--line-marks (mod i (length rillbuf--line-marks)))
                                        'face (rillbuf--series-face i))))))
    (let ((border (lambda (s) (propertize s 'face 'rillbuf-border)))
          lines)
      (dotimes (r height)
        (let ((row (- height 1 r)))
          (push (string-trim-right
                 (concat (rillbuf-pad-left (cond ((= r 0) (rillbuf--short-number high))
                                                 ((= row 0) (rillbuf--short-number low))
                                                 (t ""))
                                           axis-width)
                         " " (funcall border (if (or (= r 0) (= row 0)) "┤" "│"))
                         (mapconcat (lambda (c) (or c " ")) (aref grid row) "")))
                lines)))
      (push (concat (make-string axis-width ?\s) " "
                    (funcall border (concat "└" (make-string plot-width ?─))))
            lines)
      ;; Labels under their points, skipping those that would overlap.
      (let ((axis (make-string plot-width ?\s))
            (next 0))
        (cl-loop for label in labels for k from 0
                 for x = (funcall x-of k)
                 for start = (max 0 (min (- x (/ (string-width label) 2))
                                         (- plot-width (string-width label))))
                 when (and (>= start next) (<= (+ start (string-width label)) plot-width))
                 do (setq axis (concat (substring axis 0 start) label
                                       (substring axis (+ start (length label))))
                          next (+ start (string-width label) 1)))
        (push (string-trim-right (concat (make-string (+ axis-width 2) ?\s) axis)) lines))
      (nreverse lines))))

(rillbuf-define-component "LineChart" (node ctx)
  "Points joined by dots on a grid, the scale on the left, labels below."
  (let* ((width (rillbuf-ctx-width ctx))
         (labels (rillbuf--chart-labels node))
         (series (rillbuf--chart-series node))
         (marks-legend
          (when (cdr series)
            (let ((i -1))
              (rillbuf-flow (mapcar (lambda (s)
                                      (setq i (1+ i))
                                      (concat (propertize (aref rillbuf--line-marks
                                                                (mod i (length rillbuf--line-marks)))
                                                          'face (rillbuf--series-face i))
                                              " " (car s)))
                                    series)
                            width "  ")))))
    (list (rillbuf-block (rillbuf-node-key node)
                         (append (rillbuf--axis-title (rillbuf-text (rillbuf-prop node 'yLabel)) width)
                                 (if (and labels series)
                                     (rillbuf--line-lines labels series width
                                                          (rillbuf--chart-height node))
                                   (list (propertize "(no data)" 'face 'rillbuf-subtle)))
                                 (rillbuf--axis-title (rillbuf-text (rillbuf-prop node 'xLabel)) width)
                                 marks-legend)
                         ctx))))

;;;; Pie

(rillbuf-define-component "PieChart" (node ctx)
  "The slices as one bar split in shares, then each slice with its percentage."
  (let* ((width (rillbuf-ctx-width ctx))
         (labels (rillbuf--chart-labels node))
         (values (mapcar (lambda (v) (max 0 (or v 0)))
                         (rillbuf--numbers (rillbuf-prop node 'values))))
         (total (apply #'+ 0 values))
         (bar-width (min width 40))
         (label-width (min (/ width 2) (rillbuf--lines-width labels))))
    (list (rillbuf-block
           (rillbuf-node-key node)
           (if (<= total 0)
               (list (propertize "(no data)" 'face 'rillbuf-subtle))
             (cons
              ;; Each slice gets its share of the bar, rounded so the shares add up.
              (let ((acc 0) (drawn 0) (i -1))
                (mapconcat (lambda (v)
                             (setq i (1+ i) acc (+ acc v))
                             (let* ((upto (round (* bar-width acc) total))
                                    (n (- upto drawn)))
                               (setq drawn upto)
                               (apply #'concat (make-list n (rillbuf--shade i)))))
                           values ""))
              (cl-loop for v in values for i from 0
                       collect (concat (rillbuf--shade i) " "
                                       (rillbuf-pad (or (nth i labels) "") label-width) "  "
                                       (rillbuf-pad-left (format "%d%%" (round (* 100.0 v) total)) 4)
                                       (propertize (format "  %s" (rillbuf--short-number v))
                                                   'face 'rillbuf-subtle)))))
           ctx))))

(rillbuf-define-component "Series" (node ctx)
  "A series drawn outside a chart: its name and a sparkline of its values."
  (let* ((values (rillbuf--numbers (rillbuf-prop node 'values)))
         (present (delq nil (copy-sequence values)))
         (low (apply #'min 0 present))
         (high (apply #'max 0 present))
         (span (if (= high low) 1 (- high low))))
    (list (rillbuf-block (rillbuf-node-key node)
                         (rillbuf-wrap
                          (concat (rillbuf-text (rillbuf-prop node 'category)) " "
                                  (propertize
                                   (mapconcat (lambda (v)
                                                (if v
                                                    (string (aref "▁▂▃▄▅▆▇█"
                                                                  (min 7 (floor (* 8 (- v low)) span))))
                                                  " "))
                                              values "")
                                   'face (rillbuf--series-face 0)))
                          (rillbuf-ctx-width ctx))
                         ctx))))

(provide 'rillbuf-charts)
;;; rillbuf-charts.el ends here
