#lang racket/base
;;; The printed leaf: ink upon paper.
;;;
;;; Two steps, kept apart so that the second can be done again quickly while a
;;; control is moved. First the type is drawn as plain coverage, black on white,
;;; each word where the record puts it; damage to a sort is done here, because
;;; it is a want of ink. Then the sheet is made: paper, mould-lines, stains,
;;; what shews through from the back, and the ink laid on unevenly over all.
;;;
;;; The first step is the record's and the second is only the look of it.

(require racket/class racket/draw racket/math racket/list racket/string
         racket/unsafe/ops racket/fixnum racket/flonum
         "type.rkt" "record.rkt")

(provide MM-PER-EM page-geometry (struct-out geom) word-box
         draw-type render-ink shade (struct-out look) TONES letter-spans)

(define MM-PER-EM 4.2175)           ; a pica em, as metrics and paper.rkt have it
(define FIT-ROMAN 0.975)            ; measured: Fell roman against the engine's widths

;; Where things fall on a leaf, in millimetres.
(struct geom (w h x0 y0 type-w type-h em pitch col-w gutter nlines ncols recto?))
(define (page-geometry r p)
  (define recto? (regexp-match? #rx"r$" (leafpage-sig p)))
  (define em MM-PER-EM)
  (define ncols (max 1 (record-columns r)))
  (define n (quotient (record-lines r) ncols))
  (geom (record-leaf-w r) (record-leaf-h r)
        (if recto? (record-inner r) (- (record-leaf-w r) (record-inner r) (record-type-w r)))
        (record-head r) (record-type-w r) (record-type-h r)
        em (/ (record-type-h r) (max 1 n)) (* em (record-measure r))
        (* em (record-gutter r)) n ncols recto?))

;; The same leaf in other units.
(define (scaled g u)
  (geom (* u (geom-w g)) (* u (geom-h g)) (* u (geom-x0 g)) (* u (geom-y0 g))
        (* u (geom-type-w g)) (* u (geom-type-h g)) (* u (geom-em g)) (* u (geom-pitch g))
        (* u (geom-col-w g)) (* u (geom-gutter g)) (geom-nlines g) (geom-ncols g) (geom-recto? g)))

;; The box a word stands in: x y w h in millimetres. `line' counts down the
;; column, for the numbers in the file are lines of the page and not the column.
(define (word-box g col line w)
  (values (+ (geom-x0 g) (* col (+ (geom-col-w g) (geom-gutter g))) (* (geom-em g) (wd-x w)))
          (+ (geom-y0 g) (* line (geom-pitch g)))
          (* (geom-em g) (wd-w w)) (geom-pitch g)))

;; --- measuring the face -----------------------------------------------------
(define measure-dc (new bitmap-dc% [bitmap (make-bitmap 8 8)]))
(define extents (make-hash))
(define (extent s it?)              ; width per unit of type size
  (hash-ref! extents (cons s it?)
             (lambda ()
               (define-values (w h d a)
                 (send measure-dc get-text-extent s (if it? (italic 200) (roman 200)) #t))
               (/ w 200.0))))

(define SUPERIORS (hash #\ᵉ "e" #\ᵗ "t" #\ᶜ "c" #\ʰ "h" #\ˢ "s" #\ʳ "r"))
(define (special? c) (or (char=? c #\▮) (hash-has-key? SUPERIORS c)))
(define (char-width c it?)
  (cond [(char=? c #\▮) 0.5]
        [(hash-ref SUPERIORS c #f) => (lambda (s) (* 0.6 (extent s it?)))]
        [else (extent (string c) it?)]))
(define (natural s it?)
  (if (for/or ([c (in-string s)]) (special? c))
      (for/sum ([c (in-string s)]) (char-width c it?))
      (extent s it?)))

;; Each letter's share of the word, as (start . end) from 0 to 1. The word is
;; set solid to the width the engine gave it, so this is where the letters are.
(define (letter-spans s it?)
  (define whole (max 0.0001 (natural s it?)))
  (define plain? (not (for/or ([c (in-string s)]) (special? c))))
  (define (upto i)
    (if plain?
        (if (zero? i) 0.0 (extent (substring s 0 i) it?))
        (for/sum ([c (in-string s 0 i)]) (char-width c it?))))
  (for/list ([i (in-range (string-length s))])
    (cons (/ (upto i) whole) (/ (upto (add1 i)) whole))))

;; --- setting ----------------------------------------------------------------
(define GREYS (for/vector ([i 33]) (let ([v (exact-round (* i 4))]) (make-color v v v))))
(define white (make-color 255 255 255))
(define black (make-color 0 0 0))
(define clear-pen (make-pen #:style 'transparent))

;; The same hash for the same word on the same page, so that the ink does not
;; shift about when the page is drawn again.
(define (stir . xs)
  (for/fold ([h 2166136261]) ([x (in-list xs)])
    (for/fold ([h h]) ([c (in-string (format "~a" x))])
      (bitwise-and (* (bitwise-xor h (char->integer c)) 16777619) #xFFFFFFFF))))
(define (unit h) (/ (bitwise-and (arithmetic-shift h -7) 1023) 1023.0))

(define ASC 0.905)                  ; of the Fell faces
(define BASE 0.76)                  ; baseline, in a body of one em

;; Draw s so that it fills `w' from x, on a baseline y, in type `px' high, all in
;; the units of the drawing surface. Changing the surface's scale for each word
;; made a folio page take a second and a half; setting the letters at their own
;; places takes a twentieth of that, and is what a compositor did. The letters
;; that overhang, the long s above all, are kept with their neighbour.
(define (clusters s)
  (define n (string-length s))
  (let loop ([i 0] [out '()])
    (cond
      [(>= i n) (reverse out)]
      [else
       (define j (let run ([j i])
                   (if (and (< (add1 j) n) (memv (string-ref s j) '(#\ſ #\f))
                            (not (special? (string-ref s (add1 j)))))
                       (run (add1 j)) j)))
       (loop (add1 j) (cons (cons i (add1 j)) out))])))

(define (draw-word dc s it? x y w px sorts key)
  (define size (* px (if it? 1.06 FIT-ROMAN)))
  (define font (if it? (italic size) (roman size)))
  (define nat (* (natural s it?) size))
  (define grey (vector-ref GREYS (exact-round (* 13 (unit (stir key s))))))
  (send dc set-text-foreground grey)
  (define (is-bent i) (for/first ([r (in-list sorts)]
                                  #:when (and (= i (sort-ref-index r))
                                              (equal? (sort-ref-damage r) "bent"))) r))
  (define by-letter? (or (for/or ([c (in-string s)]) (special? c))
                         (> (abs (- w nat)) (* 0.025 w))
                         (for/or ([r (in-list sorts)]) (equal? (sort-ref-damage r) "bent"))))
  (define top (- y (* ASC size)))
  (cond
    [(not by-letter?)
     (send dc set-font font)
     (send dc draw-text s (+ x (/ (- w nat) 2)) top #t)]
    [else
     (define spans (list->vector (letter-spans s it?)))
     (for ([cl (in-list (clusters s))])
       (define i (car cl))
       (define c (string-ref s i))
       (define x1 (+ x (* w (car (vector-ref spans i)))))
       (define cw (* w (- (cdr (vector-ref spans (sub1 (cdr cl)))) (car (vector-ref spans i)))))
       (cond
         [(char=? c #\▮)            ; a sort face down prints its foot
          (send dc set-pen clear-pen) (send dc set-brush grey 'solid)
          (send dc draw-rectangle (+ x1 (* cw 0.04)) (- y (* 0.66 px)) (* cw 0.92) (* 0.8 px))]
         [(hash-ref SUPERIORS c #f)
          => (lambda (t)
               (send dc set-font (if it? (italic (* 0.6 size)) (roman (* 0.6 size))))
               (send dc draw-text t x1 (- y (* 0.6 ASC size) (* 0.3 px)) #t))]
         [else
          (define bent (is-bent i))
          (define piece (substring s i (cdr cl)))
          ;; narrow letters and wide are centred in the room they were given
          (define slack (/ (- cw (* size (extent piece it?))) 2))
          (send dc set-font font)
          (cond
            [bent
             (define a (* (if (even? (stir (sort-ref-id bent))) 1 -1)
                          (+ 0.06 (* 0.12 (sort-ref-severity bent)))))
             (define t (send dc get-transformation))
             (send dc translate (+ x1 (/ cw 2)) y)
             (send dc rotate a)
             (send dc draw-text piece (+ slack (- (/ cw 2))) (- (* ASC size)) #t)
             (send dc set-transformation t)]
            [else (send dc draw-text piece (+ x1 slack) top #t)])]))])
  (for ([r (in-list sorts)] #:when (< (sort-ref-index r) (string-length s)))
    (define sp (list-ref (letter-spans s it?) (sort-ref-index r)))
    (hurt dc r (+ x (* w (car sp))) y (* w (- (cdr sp) (car sp))) px
          (string-ref s (sort-ref-index r)))))

;; What an injury does to the print. The injuries and their severity are the
;; record's. How each one looks is drawn here, and is meant only to be like.
(define (hurt dc r x y w px c)
  (define sev (sort-ref-severity r))
  (define h (stir (sort-ref-id r)))
  (define u (unit h)) (define v (unit (stir (sort-ref-id r) "v")))
  (define tall (if (memv c (string->list "bdfhklſtABCDEFGHIJKLMNOPQRSTUVWXYZﬁﬂﬀ")) 0.68 0.43))
  (define (cut x1 y1 x2 y2 t)
    (send dc set-pen white (* t px) 'solid)
    (send dc draw-line (+ x (* w x1)) (- y (* px y1)) (+ x (* w x2)) (- y (* px y2))))
  (define (blot x1 y1 rw rh col alpha)
    (send dc set-alpha alpha)
    (send dc set-pen clear-pen) (send dc set-brush col 'solid)
    (send dc draw-ellipse (- (+ x (* w x1)) (* px rw)) (- y (* px y1) (* px rh)) (* 2 px rw) (* 2 px rh))
    (send dc set-alpha 1.0))
  (define deep (+ 0.04 (* 0.07 sev)))
  (case (sort-ref-damage r)
    [("broken-serif") (blot (if (> u 0.5) 0.08 0.92) 0.0 (* 1.1 deep) (* 0.9 deep) white 1.0)]
    [("chipped") (blot (+ 0.25 (* 0.5 u)) (* tall (+ 0.7 (* 0.3 v))) deep deep white 1.0)]
    [("nicked-bowl") (cut 0.45 (+ 0.02 (* 0.1 v)) 1.05 (+ 0.16 (* 0.16 u)) (* 0.6 deep))]
    [("cracked-stem") (cut -0.1 (* tall (+ 0.3 (* 0.3 u))) 1.1 (* tall (+ 0.36 (* 0.3 v))) (* 0.5 deep))]
    [("battered")
     (cut 0.0 (* tall u) 1.0 (* tall v) (* 0.55 deep))
     (blot v (* tall u) deep (* 0.6 deep) white 0.85)]
    [("broken-tail") (blot (+ 0.2 (* 0.3 u)) -0.2 (* 2 deep) (* 1.4 deep) white 1.0)]
    [("clogged") (blot 0.5 (* 0.5 0.43) (+ 0.05 (* 0.07 sev)) (+ 0.05 (* 0.06 sev)) black 0.75)]
    [("worn") (blot 0.5 (/ tall 2) (* 0.75 (/ w px)) (* 0.8 tall) white (+ 0.18 (* 0.32 sev)))]
    [("low") (blot 0.5 (/ tall 2) (* 0.75 (/ w px)) (* 0.8 tall) white (+ 0.3 (* 0.35 sev)))]
    [else (void)]))

;; The whole page in type. `u' is how many units of the surface make a millimetre.
(define (draw-type dc r p copy mode u)
  (define g (scaled (page-geometry r p) u))
  (define em (geom-em g))
  (define sig (leafpage-sig p))
  (define x0 (geom-x0 g)) (define y0 (geom-y0 g))
  (define x1 (+ x0 (geom-type-w g))) (define y1 (+ y0 (geom-type-h g)))
  (send dc set-text-mode 'transparent)
  (define blank? (and (string=? (leafpage-head p) "") (string=? (leafpage-signature p) "")
                      (andmap null? (leafpage-columns p))))
  ;; the rules
  (define side (* 0.55 em))
  (define top (- y0 (* 1.72 em))) (define under (- y0 (* 0.30 em)))
  (define foot (+ y1 (* 1.45 em)))
  (for ([q (in-list (leafpage-rules p))])
    (define (go a b c d) (draw-rule dc a b c d q em))
    (case (ruleinfo-place q)
      [("head") (go (- x0 side) top (+ x1 side) top)]
      [("under-head") (go (- x0 side) under (+ x1 side) under)]
      [("foot") (go (- x0 side) foot (+ x1 side) foot)]
      [("left") (go (- x0 side) top (- x0 side) foot)]
      [("right") (go (+ x1 side) top (+ x1 side) foot)]
      [("centre") (let ([c (/ (+ x0 x1) 2)]) (go c under c y1))]
      [else (void)]))
  ;; headline and direction line
  (define (line s y where [size 1.0] [it? #f] [spaced 0])
    (unless (string=? s "")
      (define w (* em size (+ (* (if it? 1.06 FIT-ROMAN) (natural s it?)))))
      (define x (case where [(left) x0] [(right) (- x1 w)] [else (/ (- (+ x0 x1) w) 2)]))
      (draw-word dc s it? x y w (* em size) '() (string-append sig "~"))))
  (line (conventional (leafpage-head p)) (- y0 (* 0.72 em)) 'centre 1.25 #t)
  (line (leafpage-number p) (- y0 (* 0.72 em)) (if (geom-recto? g) 'right 'left) 1.05)
  (define dir (+ y1 (* 0.92 em)))
  (line (leafpage-signature p) dir (if (= 1 (geom-ncols g)) 'centre 'centre))
  (line (leafpage-catchword p) dir 'right)
  ;; the text
  (for ([c (in-list (leafpage-columns p))] [ci (in-naturals)])
    (for ([l (in-list c)] [li (in-naturals)])
      (for ([w (in-list (tline-words l))])
        (define-values (bx by bw bh) (word-box g ci li w))
        (define-values (s mine?) (word-in-copy w copy mode))
        (unless (string=? s "")
          (draw-word dc s (wd-italic? w) bx (+ by (* BASE em)) bw em
                     (if mine? (wd-sorts w) '()) sig))))))

(define (conventional s) (string-replace s "  " " "))

(define (draw-rule dc a b c d q em)
  (define dmg (ruleinfo-damage q))
  (define len (max (abs (- c a)) (abs (- d b))))
  (define upright? (= a c))
  (define h (stir (ruleinfo-id q)))
  (define w (* 0.055 em))
  (define (seg t1 t2 w off)
    (send dc set-pen (make-color 18 18 18) w 'solid)
    (define (pt t) (values (+ a (* t (- c a)) (if upright? off 0)) (+ b (* t (- d b)) (if upright? 0 off))))
    (define-values (xa ya) (pt t1)) (define-values (xb yb) (pt t2))
    (send dc draw-line xa ya xb yb))
  (define gap (+ 0.2 (* 0.6 (unit h))))
  (define bent? (regexp-match? #rx"bent" dmg))
  (define hurt? (not (string=? dmg "")))
  (cond
    [(and hurt? (regexp-match? #rx"nick|gap|broken|batter" dmg))
     (define at (cond [(regexp-match? #rx"near the head" dmg) 0.06]
                      [(regexp-match? #rx"foot" dmg) 0.97] [else gap]))
     (seg 0 (- at 0.006) w 0) (seg (min 1 (+ at 0.006)) 1 w 0)]
    [(regexp-match? #rx"heavy" dmg) (seg 0 0.8 w 0) (seg 0.78 1 (* 2.1 w) 0)]
    [bent? (seg 0 0.93 w 0) (seg 0.93 1 w (* 0.06 em))]
    [else (seg 0 1 w 0)]))

;; -> (values coverage-bytes W H). One byte to a pixel, 255 where it is inked.
(define (render-ink r p copy mode ppm)
  (define W (max 1 (exact-round (* ppm (record-leaf-w r)))))
  (define H (max 1 (exact-round (* ppm (record-leaf-h r)))))
  (define bm (make-bitmap W H #f))
  (define dc (new bitmap-dc% [bitmap bm]))
  (send dc set-background white) (send dc clear)
  (send dc set-smoothing 'smoothed)
  (draw-type dc r p copy mode ppm)
  (send dc set-bitmap #f)
  (define argb (make-bytes (* 4 W H)))
  (send bm get-argb-pixels 0 0 W H argb)
  (define out (make-bytes (* W H)))
  (for ([i (in-range (* W H))])
    (unsafe-bytes-set! out i (unsafe-fx- 255 (unsafe-bytes-ref argb (unsafe-fx+ 2 (unsafe-fx* i 4))))))
  (values out W H))

;; --- paper ------------------------------------------------------------------
(struct look (ink squeeze mottle bite through tone laid foxing) #:transparent)
(define TONES (hash 'white '(247 243 232) 'cream '(238 226 198) 'brown '(219 196 154) 'grey '(224 220 208)))

(define N 256)
;; Smooth noise that repeats every 256, made once: `cells' bumps across.
(define (make-noise cells seed)
  (define g (make-pseudo-random-generator))
  (parameterize ([current-pseudo-random-generator g])
    (random-seed seed)
    (define grid (for/flvector #:length (* cells cells) ([i (* cells cells)]) (random)))
    (define out (make-bytes (* N N)))
    (define (at x y) (flvector-ref grid (+ (modulo x cells) (* cells (modulo y cells)))))
    (for* ([y N] [x N])
      (define fx (/ (* 1.0 x cells) N)) (define fy (/ (* 1.0 y cells) N))
      (define ix (exact-floor fx)) (define iy (exact-floor fy))
      (define (ease t) (* t t (- 3 (* 2 t))))
      (define tx (ease (- fx ix))) (define ty (ease (- fy iy)))
      (define a (+ (* (- 1 tx) (at ix iy)) (* tx (at (add1 ix) iy))))
      (define b (+ (* (- 1 tx) (at ix (add1 iy))) (* tx (at (add1 ix) (add1 iy)))))
      (bytes-set! out (+ x (* N y)) (min 255 (max 0 (exact-floor (* 255.99 (+ (* (- 1 ty) a) (* ty b))))))))
    out))
(define blotches (make-noise 23 5))
(define grain (make-noise 128 11))
(define clouds (make-noise 7 17))

;; ink, and the ink on the other side of the leaf (or #f) -> a bitmap.
;; folds: the chain-lines run up the leaf when the sheet is folded an odd
;; number of times and across it when an even.
(define (shade ink W H back lk ppm seed folds backing)
  (define tone (hash-ref TONES (look-tone lk) '(238 226 198)))
  (define-values (pr pg pb) (apply values tone))
  (define out (make-bytes (* 4 W H)))
  (define black-k (exact-round (* 256 (look-ink lk))))
  (define gain (exact-round (* 256 (+ 0.95 (* 1.5 (look-squeeze lk))))))
  (define mot (exact-round (* 256 (* 0.75 (look-mottle lk)))))
  (define bite (exact-round (* 46 (look-bite lk))))
  (define thr (exact-round (* 40 (look-through lk))))
  (define laid (exact-round (* 9 (look-laid lk) (min 1.0 (max 0.0 (- ppm 1.6))))))
  (define chain (exact-round (* 13 (look-laid lk))))
  (define step (max 24 (exact-round (* 256 (/ 4.0 ppm)))))   ; noise walks in mm, not pixels
  (define off (* 37 (modulo seed 97)))
  (define upright? (odd? folds))
  ;; the mould: one strength for each pixel across, one for each down
  (define laid-mm 1.05) (define chain-mm 25.0)
  (define (lines n period amp sharp)
    (for/fxvector #:length n ([i n])
      (define t (/ (modulo (exact-round (* 1000 (/ i ppm))) (exact-round (* 1000 period))) (* 1000.0 period)))
      (define d (abs (- t 0.5)))
      (exact-round (* amp (max 0.0 (- 1.0 (* sharp d)))))))
  (define across (if upright? (lines W chain-mm chain 70.0) (lines W laid-mm laid 3.2)))
  (define down   (if upright? (lines H laid-mm laid 3.2) (lines H chain-mm chain 70.0)))
  (let yloop ([y 0])
    (when (unsafe-fx< y H)
      (define row (unsafe-fx* y W))
      (define ny (unsafe-fxand (unsafe-fxrshift (unsafe-fx* (unsafe-fx+ y off) step) 8) 255))
      (define nrow (unsafe-fxlshift ny 8))
      (define cy (unsafe-fxlshift (unsafe-fxand (unsafe-fxrshift (unsafe-fx* (unsafe-fx+ y off) step) 11) 255) 8))
      (define dn (unsafe-fxvector-ref down y))
      (let xloop ([x 0])
        (when (unsafe-fx< x W)
          (define i (unsafe-fx+ row x))
          (define nx (unsafe-fxand (unsafe-fxrshift (unsafe-fx* (unsafe-fx+ x off) step) 8) 255))
          (define a0 (unsafe-bytes-ref ink i))
          (define gr (unsafe-bytes-ref grain (unsafe-fx+ nrow nx)))
          (define cl (unsafe-bytes-ref clouds (unsafe-fx+ cy (unsafe-fxand (unsafe-fxrshift (unsafe-fx* (unsafe-fx+ x off) step) 11) 255))))
          ;; the paper
          (define edge
            (if (unsafe-fx= bite 0) 0
                (let ([b (if (and (unsafe-fx> x 0) (unsafe-fx> y 0))
                             (unsafe-bytes-ref ink (unsafe-fx- (unsafe-fx- i W) 1)) 0)]
                      [c (if (and (unsafe-fx< x (unsafe-fx- W 1)) (unsafe-fx< y (unsafe-fx- H 1)))
                             (unsafe-bytes-ref ink (unsafe-fx+ (unsafe-fx+ i W) 1)) 0)])
                  (unsafe-fxrshift (unsafe-fx* bite (unsafe-fx- b c)) 8))))
          (define shown (if back (unsafe-fxrshift (unsafe-fx* thr (unsafe-bytes-ref back (unsafe-fx+ row (unsafe-fx- (unsafe-fx- W 1) x)))) 8) 0))
          (define pap
            (unsafe-fx+ (unsafe-fx- (unsafe-fx+ (unsafe-fxrshift (unsafe-fx- gr 128) 5)
                                                (unsafe-fxrshift (unsafe-fx- cl 128) 4))
                                    (unsafe-fx+ shown (unsafe-fx+ dn (unsafe-fxvector-ref across x))))
                        edge))
          ;; the ink
          (define a
            (if (unsafe-fx= a0 0) 0
                (let* ([g (unsafe-fxmin 255 (unsafe-fxrshift (unsafe-fx* a0 gain) 8))]
                       [bl (unsafe-bytes-ref blotches (unsafe-fx+ nrow nx))]
                       [lack (unsafe-fxrshift (unsafe-fx* mot (unsafe-fx- 255 (unsafe-fxrshift (unsafe-fx+ (unsafe-fx* 3 bl) (unsafe-fx* 5 gr)) 3))) 8)])
                  (unsafe-fxrshift (unsafe-fx* (unsafe-fxrshift (unsafe-fx* g (unsafe-fx- 255 lack)) 8) black-k) 8))))
          (define na (unsafe-fx- 256 a))
          (define j (unsafe-fx* i 4))
          (define-syntax-rule (mix p k) (let ([v (unsafe-fxrshift (unsafe-fx+ (unsafe-fx* (unsafe-fx+ p pap) na) (unsafe-fx* k a)) 8)])
                                          (if (unsafe-fx< v 0) 0 (if (unsafe-fx> v 255) 255 v))))
          (unsafe-bytes-set! out j 255)
          (unsafe-bytes-set! out (unsafe-fx+ j 1) (mix pr 26))
          (unsafe-bytes-set! out (unsafe-fx+ j 2) (mix pg 20))
          (unsafe-bytes-set! out (unsafe-fx+ j 3) (mix pb 16))
          (xloop (unsafe-fx+ x 1))))
      (yloop (unsafe-fx+ y 1))))
  (stain! out W H ppm seed (look-foxing lk))
  (define bm (make-bitmap W H #f))
  (send bm set-argb-pixels 0 0 W H out)
  bm)

(define (stain! out W H ppm seed amount)
  (define g (make-pseudo-random-generator))
  (parameterize ([current-pseudo-random-generator g])
    (random-seed (modulo (+ 101 (* seed 7919)) 2147483647))
    (define (blob cx cy rad strength ring?)
      (for* ([y (in-range (max 0 (exact-floor (- cy rad))) (min H (exact-ceiling (+ cy rad))))]
             [x (in-range (max 0 (exact-floor (- cx rad))) (min W (exact-ceiling (+ cx rad))))])
        (define d (/ (sqrt (+ (sqr (- x cx)) (sqr (- y cy)))) rad))
        (define n (/ (bytes-ref blotches (+ (modulo x N) (* N (modulo y N)))) 255.0))
        (define d* (+ d (* 0.35 (- n 0.5))))
        (when (< d* 1)
          (define k (* strength (if ring? (if (> d* 0.9) 1.0 0.35) (sqr (- 1 d*)))))
          (define j (* 4 (+ x (* W y))))
          (define (cut! o by) (bytes-set! out (+ j o) (max 0 (exact-round (- (bytes-ref out (+ j o)) (* by k))))))
          (cut! 1 26) (cut! 2 46) (cut! 3 66))))
    (for ([i (exact-round (* amount 46))])
      (blob (* W (random)) (* H (random)) (* ppm (+ 0.4 (* 2.6 (expt (random) 3)))) (+ 0.5 (* 0.9 (random))) #f))
    (when (and (> amount 0) (< (random) (* 0.5 amount)))
      (blob (* W (if (< (random) 0.5) 0.05 0.95)) (* H (random)) (* ppm (+ 18 (* 30 (random)))) 0.3 #t))))
