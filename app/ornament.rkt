#lang racket/base
;;; Printer's flowers, rules, initials, marbled paper, and the press itself.

(require racket/class racket/draw racket/math racket/list "type.rkt")

(provide INK RED FADED PAPER PALE rgb
         txt txt-width txt-height wrap spaced spaced-width
         flower flower-w flower-scale flower-band tailpiece rule double-rule initial-box hand leaf
         marbled plain-table draw-press shadow-box corner-flowers)

(define (rgb r g b [a 1.0]) (make-color r g b a))
(define INK   (rgb 38 26 18))
(define RED   (rgb 158 36 22))
(define FADED (rgb 112 90 66))
(define PAPER (rgb 238 226 198))
(define PALE  (rgb 247 240 220))

(define mdc (new bitmap-dc% [bitmap (make-bitmap 8 8)]))
(define wcache (make-hash))
(define (txt-width s font)
  (hash-ref! wcache (cons s font)
             (lambda () (define-values (w h d a) (send mdc get-text-extent s font #t)) w)))
(define (txt-height font) (* 1.2 (send font get-size)))

;; Draw s with its baseline at y. Returns the width.
(define (txt dc s x y font color [align 'left])
  (define w (txt-width s font))
  (define-values (tw h d a) (send mdc get-text-extent "x" font #t))
  (send dc set-font font)
  (send dc set-text-foreground color)
  (define x* (case align [(left) x] [(right) (- x w)] [else (- x (/ w 2))]))
  (send dc draw-text s x* (- y (- h d)) #t)
  w)

(define (spaced-width s font gap) (+ (for/sum ([c (in-string s)]) (txt-width (string c) font))
                                     (* gap (max 0 (sub1 (string-length s))))))
(define (spaced dc s x y font color gap [align 'left])
  (define w (spaced-width s font gap))
  (for/fold ([x (case align [(left) x] [(right) (- x w)] [else (- x (/ w 2))])])
            ([c (in-string s)])
    (txt dc (string c) x y font color)
    (+ x (txt-width (string c) font) gap))
  w)

;; Break into lines no wider than w; `first' is room already taken on the
;; opening lines, as by an initial: (list n room).
(define (wrap s font w [n-in 0] [room 0])
  (define (limit i) (if (< i n-in) (- w room) w))
  (let loop ([ws (regexp-split #px"\\s+" s)] [cur ""] [i 0] [out '()])
    (cond
      [(null? ws) (reverse (if (string=? cur "") out (cons cur out)))]
      [else
       (define try (if (string=? cur "") (car ws) (string-append cur " " (car ws))))
       (if (or (string=? cur "") (<= (txt-width try font) (limit i)))
           (loop (cdr ws) try i out)
           (loop ws "" (add1 i) (cons cur out)))])))

;; --- flowers -----------------------------------------------------------------
;; Set from the metal's own outline, so that it can be centred by what prints
;; and not by the body it stands on.
(define paths (make-hash))
(define (flower-path fount ch)      ; -> path and its box, at a size of 100
  (hash-ref! paths (cons fount ch)
             (lambda ()
               (define p (new dc-path%))
               (define f (if (= fount 1) (flowers-1 100) (flowers-2 100)))
               (send p text-outline f (string ch) 0 0 #t)
               (define-values (x y w h) (send p get-bounding-box))
               (list p x y w h))))
(define have? (and FLOWERS-1 FLOWERS-2 #t))

;; Draw one so that its print is h high with its top left at x y. -> its width
;; Cutting one from its outline is slow, and a page has a hundred of them, so a
;; print of each is kept for every size it is wanted at.
(define flower-scale (make-parameter #f))       ; dots to a unit, in a window
(define prints (make-hash))
(define (flower dc fount ch x y h color #:angle [angle 0] #:mirror [mirror? #f])
  (define k (flower-scale))
  (cond
    [(not have?) h]
    [(and k (zero? angle) (not mirror?))
     (define w (flower-w fount ch h))
     (define bm
       (hash-ref! prints (list k fount ch (exact-round (* 100 h)) (send color red) (send color green) (send color blue) (send color alpha))
                  (lambda ()
                    (when (> (hash-count prints) 600) (hash-clear! prints))
                    (define bm (make-bitmap (+ 2 (exact-ceiling w)) (+ 2 (exact-ceiling h)) #:backing-scale k))
                    (define bdc (new bitmap-dc% [bitmap bm]))
                    (send bdc set-smoothing 'smoothed)
                    (cut-flower bdc fount ch 1 1 h color 0 #f)
                    (send bdc set-bitmap #f)
                    bm)))
     (define (snap v) (/ (round (* v k)) k))
     (send dc draw-bitmap bm (snap (- x 1)) (snap (- y 1)))
     w]
    [else (cut-flower dc fount ch x y h color angle mirror?)]))
(define (cut-flower dc fount ch x y h color angle mirror?)
  (cond
    [else
     (define b (flower-path fount ch))
     (define k (/ h (max 1 (fifth b))))
     (define w (* k (fourth b)))
     (define t (send dc get-transformation))
     (send dc translate (+ x (/ w 2)) (+ y (/ h 2)))
     (unless (zero? angle) (send dc rotate angle))
     (send dc scale (if mirror? (- k) k) k)
     (send dc set-pen "black" 0 'transparent)
     (send dc set-brush color 'solid)
     (send dc draw-path (first b) (- (+ (second b) (/ (fourth b) 2)))
           (- (+ (third b) (/ (fifth b) 2))) 'winding)
     (send dc set-transformation t)
     w]))
(define (flower-w fount ch h)
  (if have? (let ([b (flower-path fount ch)]) (* (/ h (max 1 (fifth b))) (fourth b))) h))

;; A band of them, repeated to fill w and centred. The sorts of a band are cast
;; to one body, so they share a scale: the pattern gives each its own size only
;; through `h', the height of the tallest.
(define (flower-band dc fount pattern x y w h color #:ends [ends #f])
  (when have?
    (define boxes (for/list ([c (in-string pattern)]) (cons c (flower-path fount c))))
    (define tall (apply max (map (lambda (b) (sixth b)) boxes)))
    (define k (/ h tall))
    (define (wide b) (* k (fifth b)))
    (define unit (apply + (map wide boxes)))
    (define e (and ends (for/list ([c (in-string ends)]) (cons c (flower-path fount c)))))
    (define ends-w (if e (apply + (map wide e)) 0))
    (define n (max 1 (exact-floor (/ (- w ends-w) unit))))
    (define x0 (+ x (/ (- w (+ ends-w (* n unit))) 2)))
    (define mid (+ y (/ h 2)))
    (define (put b x)
      (define bh (* k (sixth b)))
      (flower dc fount (car b) x (- mid (/ bh 2)) bh color)
      (+ x (wide b)))
    (define x1 (if e (put (first e) x0) x0))
    (define x2 (for*/fold ([x x1]) ([i n] [b (in-list boxes)]) (put b x)))
    (when e (put (second e) x2))))

(define (hand dc x y h color #:left? [left? #f]) (flower dc 2 (if left? #\2 #\1) x y h color))
(define (leaf dc x y h color #:left? [left? #f]) (flower dc 2 (if left? #\a #\A) x y h color))

(define (tailpiece dc cx y h color)
  (define w (flower-w 2 #\D h))
  (define a (flower-w 2 #\A (* 0.8 h)))
  (flower dc 2 #\D (- cx (/ w 2)) y h color)
  (flower dc 2 #\a (- cx (/ w 2) a (* 0.4 h)) (+ y (* 0.1 h)) (* 0.8 h) color)
  (flower dc 2 #\A (+ cx (/ w 2) (* 0.4 h)) (+ y (* 0.1 h)) (* 0.8 h) color))

(define (corner-flowers dc x y w h s color)
  (for ([cx (list x (+ x w (- s)) x (+ x w (- s)))] [cy (list y y (+ y h (- s)) (+ y h (- s)))])
    (flower dc 1 #\S cx cy s color)))

(define (rule dc x1 y x2 color [w 1])
  (send dc set-pen color w 'solid)
  (send dc draw-line x1 y x2 y))
(define (double-rule dc x1 y x2 color)
  (rule dc x1 y x2 color 2) (rule dc x1 (+ y 3.5) x2 color 0.8))

;; A factotum: a block of ornament with a hole in it for any letter.
(define (initial-box dc ch x y s)
  (send dc set-pen INK 1.2 'solid) (send dc set-brush PALE 'solid)
  (send dc draw-rectangle x y s s)
  (when have?
    (define old (send dc get-clipping-region))
    (define r (new region% [dc dc]))
    (send r set-rectangle (+ x 1.5) (+ y 1.5) (- s 3) (- s 3))
    (when old (send r intersect old))
    (send dc set-clipping-region r)
    (define t (/ s 2.0))
    (for* ([i 2] [j 2])
      (flower dc 1 (if (even? (+ i j)) #\E #\G) (+ x (* i t) (- 1)) (+ y (* j t) (- 1)) (+ t 2) INK))
    (send dc set-clipping-region old))
  (define in (* s 0.21))
  (send dc set-pen INK 1 'solid) (send dc set-brush PALE 'solid)
  (send dc draw-rectangle (+ x in) (+ y in) (- s (* 2 in)) (- s (* 2 in)))
  (txt dc (string ch) (+ x (/ s 2)) (+ y (* s 0.695)) (roman (* s 0.62)) RED 'centre))

(define (shadow-box dc x y w h [depth 10])
  (send dc set-pen "black" 0 'transparent)
  (for ([i (in-range depth)])
    (send dc set-brush (rgb 0 0 0 (* 0.035 (- 1 (/ i depth 1.4)))) 'solid)
    (send dc draw-rounded-rectangle (- x i -2) (- y i -3) (+ w (* 2 i) -1) (+ h (* 2 i) -1) (+ 2 i))))

;; --- what it lies on ---------------------------------------------------------
;; Marbled paper: colours floated in bands and drawn through with a comb.
(define (marbled w h)
  (define W (max 1 (quotient w 2))) (define H (max 1 (quotient h 2)))
  (define out (make-bytes (* 4 W H)))
  (define palette (vector '(38 22 20) '(86 28 24) '(38 22 20) '(28 40 50) '(120 92 52)
                          '(86 28 24) '(38 22 20) '(58 66 58) '(28 40 50) '(150 128 92)))
  (define widths '#(13 9 4 11 2 12 6 5 9 2))
  (define total (for/sum ([v (in-vector widths)]) v))
  (define lut (make-vector total 0))
  (for/fold ([i 0]) ([v (in-vector widths)] [k (in-naturals)])
    (for ([j v]) (vector-set! lut (+ i j) k)) (+ i v))
  (for* ([y (in-range H)] [x (in-range W)])
    (define fx (->fl* x)) (define fy (->fl* y))
    (define wob (+ (* 9.0 (sin (+ (/ fx 61.0) (* 1.7 (sin (/ fy 83.0))))))
                   (* 5.0 (sin (+ (/ fy 37.0) (/ fx 29.0))))))
    ;; the comb: every tooth draws the colours down into a tongue, and between
    ;; the teeth they stand up in a cusp
    (define u (/ (+ fx (* 3.0 (sin (/ fy 31.0)))) 17.0))
    (define c (- u (floor u)))
    (define tooth (stir-unit (exact-floor u)))
    (define arch (* (+ 15.0 (* 9.0 tooth)) (- 1.0 (expt (abs (- (* 2.0 c) 1.0)) 2.2))))
    (define v (- (+ fy wob) arch))
    (define g (/ (+ 0.80 (* 0.12 (sin (+ (* fx 0.9) (* 1.3 fy))))) 4.0))
    (define j (* 4 (+ x (* W y))))
    (bytes-set! out j 255)
    ;; four looks at each point, so that the veins are not stepped
    (define-values (r* g* b*)
      (for/fold ([r 0] [gg 0] [b 0]) ([d (in-list '(-0.9 -0.3 0.3 0.9))])
        (define c (vector-ref palette (vector-ref lut (modulo (exact-floor (+ v d)) total))))
        (values (+ r (car c)) (+ gg (cadr c)) (+ b (caddr c)))))
    (bytes-set! out (+ j 1) (min 255 (exact-floor (* g r*))))
    (bytes-set! out (+ j 2) (min 255 (exact-floor (* g g*))))
    (bytes-set! out (+ j 3) (min 255 (exact-floor (* g b*)))))
  (define bm (make-bitmap W H #f))
  (send bm set-argb-pixels 0 0 W H out)
  bm)
(define (stir-unit n) (let ([v (* 43.758 (sin (* 12.9898 (+ n 1.0))))]) (- v (floor v))))
(define (->fl* n) (exact->inexact n))

(define (plain-table w h kind)
  (define W (max 1 (quotient w 2))) (define H (max 1 (quotient h 2)))
  (define base (if (eq? kind 'baize) '(38 58 46) '(62 64 66)))
  (define out (make-bytes (* 4 W H)))
  (define g (make-pseudo-random-generator))
  (parameterize ([current-pseudo-random-generator g])
    (random-seed 3)
    (for* ([y H] [x W])
      (define j (* 4 (+ x (* W y))))
      (define n (+ (- (random 9) 4) (if (eq? kind 'stone) (exact-round (* 5 (sin (+ (/ x 47.0) (* 2 (sin (/ y 71.0))))))) 0)))
      (bytes-set! out j 255)
      (for ([c (in-list base)] [k (in-naturals 1)]) (bytes-set! out (+ j k) (max 0 (min 255 (+ c n)))))))
  (define bm (make-bitmap W H #f))
  (send bm set-argb-pixels 0 0 W H out)
  bm)

;; --- the press ---------------------------------------------------------------
;; A common press, drawn after the plates in the manuals, in a box 300 by 330.
;; t runs from 0, at rest, to 1, with the bar pulled home.
(define (draw-press dc x y k t [color INK] [fill PALE])
  (define old (send dc get-transformation))
  (send dc translate x y) (send dc scale k k)
  (define (pen w) (send dc set-pen color w 'solid))
  (define (box x y w h [lw 1.5])
    (pen lw) (send dc set-brush fill 'solid) (send dc draw-rectangle x y w h))
  (define (line a b c d [lw 1]) (pen lw) (send dc draw-line a b c d))
  (define (poly pts [lw 1.5] [f fill])
    (pen lw) (send dc set-brush f 'solid)
    (send dc draw-polygon (for/list ([p (in-list pts)]) (cons (car p) (cadr p)))))
  ;; shading, as an engraver does it
  (define (hatch x y w h [step 3] [lw 0.6])
    (pen lw)
    (for ([i (in-range 0 w step)]) (send dc draw-line (+ x i) y (+ x i) (+ y h))))
  (define (hatch-h x y w h [step 3] [lw 0.6])
    (pen lw)
    (for ([i (in-range 0 h step)]) (send dc draw-line x (+ y i) (+ x w) (+ y i))))
  (define (grain x y w h)
    (pen 0.5)
    (for ([i (in-range 4 (- w 2) 5)] [n (in-naturals)])
      (send dc draw-line (+ x i) (+ y 4 (* 7 (modulo (* n 5) 4))) (+ x i) (+ y h -4 (- (* 9 (modulo (* n 3) 4)))))))
  (define drop (* 10 t))
  ;; the floor
  (line 4 318 296 318 1) (hatch-h 10 320 280 7 2.4 0.5)
  ;; feet and the stay behind
  (box 40 306 70 12) (box 170 306 70 12)
  (hatch 88 307 22 10 2.5) (hatch 218 307 22 10 2.5)
  ;; the winter, between the cheeks, low
  (box 74 238 132 20) (hatch-h 76 250 128 8 2.2)
  ;; the far rails and the carriage
  (box 14 224 280 7 1.2) (hatch-h 14 228 280 3 1.2 0.5)
  (poly '((24 231) (32 231) (32 306) (24 306)) 1.2)
  (poly '((268 231) (276 231) (276 306) (268 306)) 1.2)
  (hatch 28 232 4 74 1.6 0.5) (hatch 272 232 4 74 1.6 0.5)
  ;; the coffin, with the stone and the forme on it
  (box 92 206 104 18) (hatch-h 93 218 102 5 1.8)
  (box 98 200 92 6 1.1) (hatch 99 201 90 4 1.6 0.5)
  ;; tympan and frisket thrown back, when there is no sheet under the platen
  (define open (- 1 t))
  (define ang (* open 0.98))
  (define (swing ox oy len a) (list (+ ox (* len (cos a))) (- oy (* len (sin a)))))
  (define tip (swing 196 203 84 ang))
  (poly (list '(196 206) '(196 201) (swing 196 201 84 ang) (swing 196 206 84 ang)) 1.4)
  (define f2 (swing (first tip) (second tip) 70 (+ ang (* 0.42 open))))
  (pen 1) (when (> open 0.15) (send dc draw-line (first tip) (second tip) (first f2) (second f2))
            (send dc draw-line (+ 3 (first tip)) (+ 3 (second tip)) (+ 3 (first f2)) (+ 3 (second f2)))
            (send dc draw-line (first f2) (second f2) (+ 3 (first f2)) (+ 3 (second f2))))
  ;; the rounce, that runs the carriage in
  (pen 1.4) (send dc set-brush fill 'solid) (send dc draw-ellipse 52 226 15 15)
  (line 59 233 (+ 59 (* 16 (cos (* 5 t)))) (+ 233 (* 16 (sin (* 5 t)))) 2.2)
  ;; the head, which holds the nut
  (box 76 64 128 26) (hatch-h 78 78 124 11 2.4) (grain 78 64 124 14)
  ;; the spindle: screw, eye, hose, platen
  (box 130 90 20 (+ 22 drop) 1.2)
  (for ([i (in-range 0 (+ 18 drop) 4)]) (line 130 (+ 94 i) 150 (+ 91 i) 0.8))
  ;; the till, through which the hose is guided
  (box 76 140 128 13) (hatch-h 78 147 124 5 1.8)
  (box 124 (+ 112 drop) 32 (- 60 0) 1.4) (hatch 143 (+ 113 drop) 13 58 2.2)
  (box 76 140 46 13) (box 158 140 46 13) (hatch-h 78 147 43 5 1.8) (hatch-h 160 147 43 5 1.8)
  (box 133 (+ 172 drop) 14 12 1.1)
  (box 100 (+ 184 drop -4) 80 10 1.6) (hatch-h 101 (+ 186 drop) 78 4 1.5)
  (for ([px '(104 176)]) (line px (+ 180 drop) (if (< px 140) 126 154) (+ 168 drop) 0.8))
  ;; the cheeks
  (for ([cx '(60 204)])
    (box cx 34 16 272 1.8) (hatch (+ cx 10) 35 6 270 2.0 0.6) (grain cx 36 9 266))
  ;; the cap
  (poly '((46 34) (50 20) (230 20) (234 34)) 1.8) (hatch-h 50 27 182 6 1.8)
  (poly '((60 20) (72 8) (208 8) (220 20)) 1.4) (hatch-h 70 14 142 5 1.8 0.5)
  ;; the bar, through the eye of the spindle and round to the man
  (define bx (+ 140 (* 122 (cos (- 0.18 (* 1.35 t))))))
  (define by (+ 122 drop (* 26 (sin (+ 0.35 (* 1.2 t))))))
  (define path (new dc-path%))
  (send path move-to 118 (+ 118 drop))
  (send path curve-to 160 (+ 120 drop) (- bx 40) (+ 118 drop) bx by)
  (send dc set-brush "black" 'transparent)
  (pen 5.2) (send dc draw-path path)
  (send dc set-pen fill 2.6 'solid) (send dc draw-path path)
  (pen 1.2) (send dc set-brush color 'solid)
  (send dc draw-ellipse (- bx 5) (- by 5) 12 12)
  (send dc set-transformation old))
