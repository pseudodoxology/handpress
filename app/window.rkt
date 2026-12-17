#lang racket/base
;;; The window.
;;;
;;; One canvas, drawn by hand, so that the whole of it can be a printed page:
;;; on the left the directions to the house, on the right the book. While it is
;;; drawn every part that answers to the mouse or the keyboard leaves a `zone'
;;; behind it, and the events look there. Nothing is kept twice, so what is
;;; seen and what can be pressed cannot come apart.

(require racket/class racket/gui/base racket/list racket/string racket/math
         racket/file racket/port racket/place racket/runtime-path racket/path
         "type.rkt" "record.rkt" "plate.rkt" "ornament.rkt" "options.rkt" "run.rkt"
         (only-in "../vocabulary.rkt" DEVIATION-KINDS deviation-kind-id deviation-kind-ink
                  deviation-kind-class deviation-kind-desc)
         (only-in "../typecase.rkt" LOWER-CASE-LEFT LOWER-CASE-RIGHT UPPER-CASE-LAY))

(provide open-window)

(define-runtime-path hamlet "../samples/hamlet.txt")
(define-runtime-path fell-roman "type/IMFeENrm28P.otf")
(define-runtime-path type-note "type/README.txt")

;; ---------------------------------------------------------------------------
;; Where things are kept
;; ---------------------------------------------------------------------------
(define home
  (let ([e (getenv "HANDPRESS_HOME")])
    (if e (string->path e) (build-path (find-system-path 'pref-dir) "Hand-Press"))))
(define work (build-path home "work"))
(define own-copy (build-path home "My own copy.txt"))
(define settings-file (build-path home "settings.rktd"))

;; ---------------------------------------------------------------------------
;; State
;; ---------------------------------------------------------------------------
(define rec #f)                 ; the record being shewn
(define report '())             ; lines of the account
(define source-path #f)         ; the copy
(define view 'book)             ; book | sheet | case | copies | account
(define chap 1)
(define scroll 0.0)             ; of the directions
(define opening 0)              ; leaf 1 recto is opening 0
(define forme-i 0)
(define metal? #f)
(define copy-i 0)
(define zoom 1.0) (define pan-x 0.0) (define pan-y 0.0)
(define side-scroll 0.0)        ; of the case, the copies and the account
(define side-limit 0.0)
(define case-char #\e)
(define account-part 0)
(define live? #t)
(define hidden-kinds '())
(define flash #f)               ; (list page-index word)

(define press #f) (define press-ready? #f)
(define job-n 0) (define job-running #f) (define job-started 0.0)
(define wanted? #f) (define stage "") (define trouble #f)
(define exporting #f)

(define frame #f) (define canvas #f)
(define mx -1) (define my -1)
(define focus #f)               ; id of the control the keyboard is on
(define kb-focus? #f)           ; shewn only when the keyboard put it there
(define editing #f) (define edit-text "") (define caret 0) (define all-selected? #f)
(define drag-zone #f)
(define drag-from #f)
(define help-now #f)
(define notice #f)              ; something done, said once

(define (refresh) (when canvas (send canvas refresh)))

;; ---------------------------------------------------------------------------
;; Zones
;; ---------------------------------------------------------------------------
(struct zone (x y w h id cursor click drag key help))
(define zones '())
(define (zone! x y w h #:id [id #f] #:cursor [c 'hand] #:click [click #f]
               #:drag [drag #f] #:key [key #f] #:help [help #f])
  (set! zones (cons (zone x y w h id c click drag key help) zones)))
;; One behind those already made, so that the wheel knows where it is.
(define (zone-under! x y w h)
  (set! zones (append zones (list (zone x y w h #f 'arrow #f #f #f #f)))))
(define (zone-at x y)
  (for/first ([z (in-list zones)]
              #:when (and (<= (zone-x z) x (+ (zone-x z) (zone-w z)))
                          (<= (zone-y z) y (+ (zone-y z) (zone-h z))))) z))
(define (over? x y w h) (and (<= x mx (+ x w)) (<= y my (+ y h))))
(define (presses act)           ; what Enter and the space bar do to a control
  (lambda (k) (and (memv k '(#\return #\space)) (begin (act) #t))))

;; ---------------------------------------------------------------------------
;; The press
;; ---------------------------------------------------------------------------
(define (warm-press!)
  (set! press-ready? #f)
  (set! press (open-press))
  (define p press)
  (thread
   (lambda ()
     (let loop ()
       (define m (sync p (place-dead-evt p)))
       (when (and (pair? m) (eq? p press))
         (queue-callback (lambda () (when (eq? p press) (from-press m))))
         (loop))))))

(define (from-press m)
  (define n (car m))
  (define what (cadr m))
  (cond
    [(eq? what 'ready) (set! press-ready? #t) (when wanted? (pull!))]
    [(and job-running (= n job-running))
     (case what
       [(stage) (set! stage (caddr m))]
       [(report) (unless exporting (set! report (caddr m)))]
       [(ok)
        (set! job-running #f) (set! trouble #f)
        (cond [exporting (finish-export!)]
              [else (take-record! (caddr m))])
        (when wanted? (pull!))]
       [(failed)
        (set! job-running #f) (set! exporting #f)
        (set! trouble (plain-trouble (caddr m)))
        (when wanted? (pull!))])])
  (refresh))

;; The engine's own words, less the machinery round them.
(define (plain-trouble s)
  (define one (string-join (string-split (regexp-replace #px"^[a-z0-9/:>.-]+: " s "")) " "))
  (if (> (string-length one) 260) (string-append (substring one 0 257) "...") one))

(define (pull!)
  (cond
    [(not source-path) (set! trouble "There is no copy at the case. Open a document in the first chapter.")]
    [(not (file-exists? source-path))
     (set! wanted? #f)
     (set! trouble (format "The copy cannot be found: ~a" source-path))]
    [(zero? (file-size source-path))
     (set! wanted? #f)
     (set! trouble (format "There is nothing written in ~a." (source-name)))]
    [(or job-running (not press-ready?)) (set! wanted? #t)]
    [else
     (set! wanted? #f) (set! trouble #f)
     (save-settings!)
     (make-directory* work)
     (start-job! work (append (engine-arguments)
                              '(("quiet?" . #t) ("tei?" . #t) ("copy-texts" . 0))))])
  (refresh))

(define (start-job! dir args)
  (set! job-n (add1 job-n)) (set! job-running job-n)
  (set! job-started (current-inexact-milliseconds))
  (set! stage "casting off")
  (set! notice #f)
  (send-job press job-n (path->string source-path) (path->string dir) args))

(define (leave-off!)
  (when job-running
    (place-kill press)
    (set! job-running #f) (set! wanted? #f) (set! exporting #f)
    (warm-press!) (refresh)))

(define live-timer (new timer% [notify-callback (lambda () (pull!))]))
(define look-timer (new timer% [notify-callback (lambda () (save-settings!))]))
(on-option-change
 (lambda (o)
   (if (and (opt-kw o) live?)
       (send live-timer start 450 #t)
       (send look-timer start 1500 #t))
   (case (opt-id o)
     [(table) (set! table-bm #f)]
     [(letters) (hash-clear! inks) (drop-leaves!)]
     [(marks damage-marks numbers) (void)]
     [else (when (= (opt-chapter o) 10) (drop-leaves!))])
   (refresh)))

;; ---------------------------------------------------------------------------
;; What the record says, gathered once
;; ---------------------------------------------------------------------------
(define words-all '())                  ; (list page column line word)
(define formes '())
(define sort-count (make-hasheqv))      ; char -> how often printed
(define sort-pieces (make-hasheqv))     ; char -> hash id -> (damage severity places)
(define kind-count (make-hash))
(define variants '())
(define page-of (hash))                 ; sig -> index

(define (take-record! r)
  (define same? (and rec (= (length (record-pages rec)) (length (record-pages r)))
                     (= (record-leaf-w rec) (record-leaf-w r))
                     (= (record-leaf-h rec) (record-leaf-h r))))
  (set! rec r)
  (hash-clear! inks) (drop-leaves!)
  (unless same?
    (hash-clear! ghosts) (set! opening 0) (set! forme-i 0) (set! zoom 1.0)
    (set! pan-x 0.0) (set! pan-y 0.0) (set! side-scroll 0.0))
  (define pages (record-pages r))
  (set! copy-i (min copy-i (max 0 (sub1 (length (record-copies r))))))
  (set! formes (remove-duplicates (map leafpage-forme pages)))
  (set! forme-i (min forme-i (max 0 (sub1 (length formes)))))
  (set! sort-count (make-hasheqv)) (set! sort-pieces (make-hasheqv)) (set! kind-count (make-hash))
  (set! page-of (for/hash ([p (in-list pages)] [i (in-naturals)]) (values (leafpage-sig p) i)))
  (set! words-all (record-words r))
  (set! variants (filter (lambda (x) (> (length (wd-readings (cadddr x))) 1)) words-all))
  (for ([x (in-list words-all)])
    (define w (cadddr x)) (define p (car x))
    (hash-update! kind-count (wd-cause w) add1 0)
    (for ([c (in-string (wd-glyph w))]) (hash-update! sort-count c add1 0))
    (for ([s (in-list (wd-sorts w))] #:when (< (sort-ref-index s) (string-length (wd-glyph w))))
      (define c (string-ref (wd-glyph w) (sort-ref-index s)))
      (define h (hash-ref! sort-pieces c make-hash))
      (hash-update! h (sort-ref-id s)
                    (lambda (v) (list (car v) (cadr v) (cons (list p w) (caddr v))))
                    (list (sort-ref-damage s) (sort-ref-severity s) '()))))
  (set! account #f) (set! flash #f)
  (when frame (send frame set-label (format "The Hand-Press: ~a" (source-name)))))

(define (file-name p) (let-values ([(b n d) (split-path p)]) (path->string n)))
(define (source-name)
  (cond [(not source-path) "none"]
        [(equal? source-path own-copy) "your own words"]
        [else (file-name source-path)]))
(define (the-copy)
  (if (and rec (pair? (record-copies rec))) (list-ref (record-copies rec) copy-i) ""))
(define (copy-letter id) (string-upcase (regexp-replace #rx"^copy" id "")))
(define (page-at i) (list-ref (record-pages rec) i))

;; ---------------------------------------------------------------------------
;; Drawn leaves, kept
;; ---------------------------------------------------------------------------
(define inks (make-hash))       ; (page copy mode ppm) -> (list bytes W H)
(define leaves (make-hash))     ; (page copy mode ppm metal) -> bitmap
(define ghosts (make-hash))     ; page -> last print, shewn until the new one is ready
(define waiting '())
(define drawing? #f)

(define (drop-leaves!) (hash-clear! leaves) (set! waiting '()))

(define (current-look)
  (look (value-of 'ink) (value-of 'squeeze) (value-of 'mottle) (value-of 'bite)
        (value-of 'through) (value-of 'tone) (value-of 'laid) (value-of 'foxing)))

(define (ink-of i ppm)
  (define key (list i (the-copy) (value-of 'letters) ppm))
  (when (> (hash-count inks) 60) (hash-clear! inks))
  (hash-ref! inks key
             (lambda ()
               (define-values (b W H)
                 (render-ink rec (page-at i) (the-copy) (value-of 'letters) ppm))
               (list b W H))))

;; The other side of the same leaf.
(define (back-of i)
  (let ([j (if (even? i) (add1 i) (sub1 i))])
    (and (< -1 j (length (record-pages rec))) j)))

;; How often the sheet was folded, which the record gives as the format.
(define (folds)
  (cond [(regexp-match? #rx"^2°" (record-collation rec)) 1]
        [(regexp-match? #rx"^8°" (record-collation rec)) 3]
        [else 2]))

(define (make-leaf! key)
  (define i (first key)) (define ppm (fourth key)) (define metal (fifth key))
  (define ink (ink-of i ppm))
  (define bm
    (if metal
        (metal-leaf (first ink) (second ink) (third ink))
        (shade (first ink) (second ink) (third ink)
               (and (> (value-of 'through) 0) (back-of i) (first (ink-of (back-of i) ppm)))
               (current-look) ppm i (folds) 1)))
  (when (> (hash-count leaves) 40) (hash-clear! leaves))
  (hash-set! leaves key bm)
  (unless metal (hash-set! ghosts i bm)))

;; -> the leaf if it is drawn already; if not, ask for it, and meanwhile give
;; back the last print of it, if there was one.
(define (leaf-bitmap i ppm [metal #f])
  (define key (list i (the-copy) (value-of 'letters) ppm metal))
  (or (hash-ref leaves key #f)
      (begin
        (unless (member key waiting) (set! waiting (append waiting (list key))))
        (draw-some!)
        (and (not metal) (hash-ref ghosts i #f)))))
(define (draw-some!)
  (unless drawing?
    (set! drawing? #t)
    (queue-callback
     (lambda ()
       (set! drawing? #f)
       (when (and (pair? waiting) rec)
         (define k (car waiting))
         (set! waiting (cdr waiting))
         (when (< (first k) (length (record-pages rec))) (make-leaf! k))
         (when (pair? waiting) (draw-some!))
         (refresh)))
     #f)))

;; The forme itself, as it lay on the stone, the type standing in relief.
(define (metal-leaf ink W H)
  (define out (make-bytes (* 4 W H)))
  (for* ([y (in-range H)] [x (in-range W)])
    (define i (+ (* y W) x))
    (define a (bytes-ref ink i))
    (define u (if (and (> x 0) (> y 0)) (bytes-ref ink (- i W 1)) 0))
    (define d (if (and (< x (sub1 W)) (< y (sub1 H))) (bytes-ref ink (+ i W 1)) 0))
    (define v (+ 44 (quotient (* a 150) 255) (quotient (* 60 (- d u)) 255)))
    (define j (* 4 i))
    (define (lim n) (max 0 (min 255 n)))
    (bytes-set! out j 255)
    (bytes-set! out (+ j 1) (lim (+ v 4)))
    (bytes-set! out (+ j 2) (lim (+ v 1)))
    (bytes-set! out (+ j 3) (lim (- v 8))))
  (define bm (make-bitmap W H #f))
  (send bm set-argb-pixels 0 0 W H out)
  bm)

;; ---------------------------------------------------------------------------
;; Paper for the window
;; ---------------------------------------------------------------------------
(define sheets (make-hash))
(define (sheet-bitmap W H seed)
  (when (> (hash-count sheets) 14) (hash-clear! sheets))
  (hash-ref! sheets (list W H seed)
             (lambda ()
               (shade (make-bytes (* W H) 0) W H #f (look 1.0 0.0 0.0 0.0 0.0 'cream 0.45 0.05)
                      4.0 seed 1 1))))
(define (draw-sheet dc x y w h seed)
  (send dc draw-bitmap (sheet-bitmap (max 1 (exact-ceiling w)) (max 1 (exact-ceiling h)) seed) x y))
(define (slip dc x y w h seed)
  (shadow-box dc x y w h 6)
  (draw-sheet dc x y w h seed)
  (send dc set-brush "black" 'transparent)
  (send dc set-pen (rgb 38 26 18 0.55) 0.8 'solid)
  (send dc draw-rectangle (+ x 3) (+ y 3) (- w 6) (- h 6)))

(define table-bm #f) (define table-size #f)
(define (draw-table dc x y w h)
  (define size (list (exact-ceiling w) (exact-ceiling h)))
  (unless (and table-bm (equal? size table-size))
    (set! table-size size)
    (set! table-bm (if (eq? (value-of 'table) 'marbled)
                       (marbled (+ 2 (first size)) (+ 2 (second size)))
                       (plain-table (+ 2 (first size)) (+ 2 (second size)) (value-of 'table)))))
  (define t (send dc get-transformation))
  (send dc translate x y) (send dc scale 2 2)
  (send dc draw-bitmap table-bm 0 0)
  (send dc set-transformation t)
  (fill dc (rgb 10 6 4 0.26))
  (send dc draw-rectangle x y w h))

(define (fill dc color)
  (send dc set-pen "black" 0 'transparent)
  (send dc set-brush color 'solid))
(define (clipped dc x y w h draw)
  (define old (send dc get-clipping-region))
  (define clip (new region% [dc dc]))
  (send clip set-rectangle x y (max 0 w) (max 0 h))
  (when old (send clip intersect old))
  (send dc set-clipping-region clip)
  (begin0 (draw) (send dc set-clipping-region old)))
(define (rule-v dc x y1 y2 color w) (send dc set-pen color w 'solid) (send dc draw-line x y1 x y2))
;; A thumb to slide, where there is more than can be seen.
(define (thumb dc x top bottom at limit set)
  (when (> limit 0)
    (define track (- bottom top))
    (define hh (max 30 (* track (/ track (+ track limit)))))
    (define yy (+ top (* (- track hh) (/ (min at limit) limit))))
    (rule-v dc x top bottom (rgb 38 26 18 0.22) 1)
    (rule-v dc x yy (+ yy hh) (rgb 38 26 18 0.75) 3)
    (zone! (- x 7) top 14 track #:cursor 'arrow
           #:drag (lambda (a b)
                    (set (max 0.0 (min limit (* limit (/ (- b top (/ hh 2)) (max 1 (- track hh)))))))
                    (refresh)))))

(define (first-up s)
  (if (string=? s "") s (string-append (string (char-upcase (string-ref s 0))) (substring s 1))))
(define (uncap s)
  (if (string=? s "") s (string-append (string (char-downcase (string-ref s 0))) (substring s 1))))
(define (first-sentence s)
  (let ([m (regexp-match #px"^.*?[.](?= |$)" s)]) (if m (car m) s)))
(define (shorten s f w)
  (if (<= (txt-width s f) w) s
      (let loop ([n (sub1 (string-length s))])
        (define t (string-append (substring s 0 (max 1 n)) "…"))
        (if (or (<= n 1) (<= (txt-width t f) w)) t (loop (sub1 n))))))
(define (number-word n)
  (if (<= 0 n 12)
      (list-ref '("no" "one" "two" "three" "four" "five" "six" "seven" "eight"
                       "nine" "ten" "eleven" "twelve") n)
      (number->string n)))
(define DIM (rgb 84 64 46))

;; ---------------------------------------------------------------------------
;; The directions, on the left
;; ---------------------------------------------------------------------------
(define LW 432)
(define M 26)
(define ROMANS '("" "I" "II" "III" "IV" "V" "VI" "VII" "VIII" "IX" "X" "XI"))
(define scroll-limit 0.0)

(define (focus-mark dc id x y)
  (when (and kb-focus? focus (equal? focus id)) (hand dc (- x 23) (- y 10) 10 RED)))

;; A quatrefoil in the box, for yes.
(define (tick-mark dc x y)
  (define w (flower-w 2 #\C 11))
  (flower dc 2 #\C (- (+ x 6.5) (/ w 2)) (+ y 1) 11 RED))

;; A word that can be pressed. -> its width
(define (press-word dc s x y font color id act #:help [help #f] #:align [align 'left])
  (define tw (txt-width s font))
  (define x* (case align [(right) (- x tw)] [(centre) (- x (/ tw 2))] [else x]))
  (define h (* 1.25 (send font get-size)))
  (define hot? (over? x* (- y (* 0.8 h)) tw h))
  (txt dc s x* y font (if hot? INK color))
  (rule dc x* (+ y 3) (+ x* tw) (if hot? INK color) (if hot? 1.2 0.6))
  (when id (focus-mark dc id x* y))
  (zone! x* (- y (* 0.8 h)) tw (* 1.1 h) #:id id #:click (lambda (a b) (act)) #:help help
         #:key (presses act))
  tw)

(define (draw-directions dc H)
  (draw-sheet dc 0 0 LW H 41)
  (define x0 M) (define x1 (- LW M)) (define w (- x1 x0))
  ;; the title
  (flower-band dc 1 "BC" x0 14 w 21 INK #:ends "AD")
  (let* ([f1 (roman 25)] [f2 (roman 41)] [gap 2.6]
         [w1 (spaced-width "THE" f1 gap)] [tw (+ w1 14 (spaced-width "HAND-PRESS" f2 gap))]
         [x (+ x0 (/ (- w tw) 2))])
    (spaced dc "THE" x 72 f1 INK gap)
    (spaced dc "HAND-PRESS" (+ x w1 14) 72 f2 RED gap))
  (txt dc "shewing a Book through every hand that makes it" (/ (+ x0 x1) 2) 92 (italic 16) INK 'centre)
  (double-rule dc x0 102 x1 INK)
  ;; the contents
  (define half (exact-ceiling (/ (length CHAPTERS) 2)))
  (for ([c (in-list CHAPTERS)] [i (in-naturals)])
    (define col (quotient i half)) (define row (remainder i half))
    (define n (chapter-n c))
    (define x (+ x0 (* col (/ (+ w 12) 2)))) (define y (+ 122 (* row 18.5)))
    (define cw (- (/ w 2) 4))
    (define here? (= n chap))
    (define hot? (over? x (- y 14) cw 18))
    (define color (cond [here? RED] [hot? INK] [else DIM]))
    (txt dc (string-append (list-ref ROMANS n) ".") (+ x 26) y (roman 14) color 'right)
    (define tw (txt dc (chapter-title c) (+ x 32) y (if here? (roman 15.5) (italic 15.5)) color))
    (when (ormap opt-changed? (options-in n)) (txt dc "*" (+ x 35 tw) y (roman 15) RED))
    (when hot? (rule dc (+ x 32) (+ y 3) (+ x 32 tw) color 0.7))
    (focus-mark dc (list 'chapter n) (+ x 12) y)
    (define (go) (stop-editing!) (set! chap n) (set! scroll 0.0) (refresh))
    (zone! x (- y 14) cw 18 #:id (list 'chapter n) #:click (lambda (a b) (go)) #:key (presses go)))
  (define top (+ 122 (* half 18.5) -6))
  (rule dc x0 top x1 INK 0.8)
  ;; the chapter, which slides between two rules
  (define foot (- H 146))
  (define before zones)
  (define end
    (clipped dc 0 (+ top 1) LW (- foot top 1)
             (lambda () (draw-chapter dc x0 (- (+ top 12) scroll) w))))
  ;; only what can be seen may be pressed
  (set! zones
        (append (for/list ([z (in-list (take zones (- (length zones) (length before))))]
                           #:when (and (> (+ (zone-y z) (zone-h z)) (+ top 6)) (< (zone-y z) (- foot 6))))
                  (define y (max (zone-y z) top))
                  (struct-copy zone z [y y] [h (- (min (+ (zone-y z) (zone-h z)) foot) y)]))
                before))
  (set! scroll-limit (max 0.0 (- (+ end scroll) foot -4)))
  (when (> scroll scroll-limit) (set! scroll scroll-limit) (refresh))
  (thumb dc (- LW 11) (+ top 8) (- foot 8) scroll scroll-limit (lambda (v) (set! scroll v)))
  (double-rule dc x0 foot x1 INK)
  (draw-help dc x0 (+ foot 4) w)
  (draw-bar dc x0 (- H 60) w))

(define (draw-chapter dc x y w)
  (define c (list-ref CHAPTERS (sub1 chap)))
  (spaced dc (string-upcase (chapter-title c)) (+ x (/ w 2)) (+ y 16) (roman 19) INK 1.6 'centre)
  ;; the opening, with its initial
  (define by (+ y 30))
  (define s (chapter-blurb c))
  (define f (roman 15.5))
  (define box 56)
  (initial-box dc (string-ref s 0) x by box)
  (define lines (wrap (substring s 1) f w 3 (+ box 8)))
  (for ([l (in-list lines)] [i (in-naturals)])
    (txt dc l (if (< i 3) (+ x box 8) x) (+ by 13 (* i 19)) f INK))
  (define y1 (+ by (max (+ box 10) (+ 4 (* 19 (length lines))))))
  (define os (options-in chap))
  (define y2
    (cond
      [(ormap opt-changed? os)
       (press-word dc "Put this chapter back as the house keeps it" (+ x w) (+ y1 12) (italic 14) RED 'reset
                   (lambda () (reset-chapter! chap) (refresh)) #:align 'right
                   #:help "Every control of this chapter returns to its first setting. A red star marks what has been changed.")
       (+ y1 22)]
      [else (+ y1 4)]))
  (define y3 (if (= chap 1) (draw-source dc x y2 w) y2))
  (define y4 (for/fold ([y y3]) ([o (in-list os)]) (draw-option dc o x y w)))
  (define y5 (case chap
               [(10) (draw-legend dc x y4 w)]
               [(11) (draw-send dc x y4 w)]
               [else y4]))
  (tailpiece dc (+ x (/ w 2)) (+ y5 12) 14 INK)
  (+ y5 40))

(define (draw-source dc x y w)
  (define s "The copy at the case:")
  (txt dc s x (+ y 14) (roman 16) INK)
  (define nx (+ x 8 (txt-width s (roman 16))))
  (txt dc (shorten (source-name) (italic 16) (- (+ x w) nx)) nx (+ y 14) (italic 16) INK)
  (define y2 (+ y 36))
  (define a (press-word dc "Open a document" (+ x 14) y2 (italic 16) RED 'open open-document!
                        #:help "Plain text, Markdown, TEI, Word, HTML, LaTeX or PDF. Plain text and TEI are the surest."))
  (define b (press-word dc "Write it yourself" (+ x 14 a 22) y2 (italic 16) RED 'write write-own!
                        #:help "Opens a sheet to write or paste on. What you write is set in type when you send it to the case."))
  (press-word dc "Hamlet" (+ x 14 a b 44) y2 (italic 16) RED 'sample
              (lambda () (use-source! (simplify-path hamlet)))
              #:help "A scene of Hamlet, which comes with the press. It is printed in about a second, and is good for trying things.")
  (+ y 54))

(define (draw-option dc o x y w)
  (define id (opt-id o))
  (define v (value-of id))
  (define lf (roman 16))
  (define help (opt-help o))
  (define (label)
    (define lw (txt dc (opt-label o) x (+ y 15) lf INK))
    (when (opt-changed? o) (txt dc "*" (+ x lw 3) (+ y 15) lf RED))
    (focus-mark dc id x (+ y 15))
    lw)
  (define (help-zone h) (zone! x y w h #:cursor 'arrow #:help help))
  (case (opt-kind o)
    [(tick)
     (help-zone 26)
     (send dc set-pen INK 1.1 'solid) (send dc set-brush PALE 'solid)
     (send dc draw-rectangle x (+ y 4) 13 13)
     (when v (tick-mark dc x (+ y 4)))
     (define lw (txt dc (opt-label o) (+ x 22) (+ y 16) lf INK))
     (when (opt-changed? o) (txt dc "*" (+ x lw 25) (+ y 16) lf RED))
     (focus-mark dc id x (+ y 16))
     (define (flip) (set-value! id (not v)))
     (zone! x y (+ lw 24) 24 #:id id #:click (lambda (a b) (flip)) #:help help #:key (presses flip))
     (+ y 27)]
    [(choose)
     (define cf (italic 16))
     (define lw (txt-width (opt-label o) lf))
     (define choices (opt-choices o))
     ;; on the same line as the label where there is room, and turned over where not
     (define start (+ x lw 18))
     (define whole (+ (for/sum ([c (in-list choices)]) (txt-width (cdr c) cf)) (* 15 (sub1 (length choices)))))
     (define-values (x1 y1) (if (<= (+ start whole) (+ x w)) (values start (+ y 15)) (values (+ x 14) (+ y 35))))
     (define-values (places bottom)
       (for/fold ([out '()] [cx x1] [cy y1] #:result (values (reverse out) cy)) ([c (in-list choices)])
         (define cw (txt-width (cdr c) cf))
         (define over (> (+ cx cw) (+ x w 1)))
         (define px (if over (+ x 14) cx)) (define py (if over (+ cy 20) cy))
         (values (cons (list c px py cw) out) (+ px cw 15) py)))
     (help-zone (- (+ bottom 8) y))
     (label)
     (for ([pl (in-list places)])
       (define-values (c px py cw) (apply values pl))
       (define on? (equal? (car c) v))
       (define hot? (over? px (- py 14) cw 19))
       (txt dc (cdr c) px py cf (cond [on? RED] [hot? INK] [else FADED]))
       (when (or on? hot?) (rule dc px (+ py 4) (+ px cw) (if on? RED FADED) (if on? 1.4 0.6)))
       (zone! (- px 4) (- py 15) (+ cw 8) 20 #:id id #:help help
              #:click (lambda (a b) (focus! id) (set-value! id (car c)))
              #:key (lambda (k)
                      (define (step d)
                        (define i (or (index-where choices (lambda (c) (equal? (car c) v))) 0))
                        (set-value! id (car (list-ref choices (modulo (+ i d) (length choices)))))
                        #t)
                      (case k [(right down #\space) (step 1)] [(left up) (step -1)] [else #f]))))
     (+ bottom 14)]
    [(slide)
     (help-zone 40)
     (define llw (label))
     (define lo (opt-lo o)) (define hi (opt-hi o)) (define st (opt-step o))
     (define none? (and (opt-none o) #t))
     ;; small rates get the greater part of the line, or the first notch would
     ;; be past anything believable
     (define bend (if (and (zero? lo) (<= hi 0.05)) 2.5 1.0))
     (define tx (+ x 14)) (define tw (- w 28)) (define ty (+ y 29))
     (define nx (if none? 22 0))
     (define (at v) (if v (+ tx nx (* (- tw nx) (expt (/ (* 1.0 (- v lo)) (- hi lo)) (/ 1 bend)))) tx))
     (define (round-to v)
       (define r (+ lo (* (round (/ (- v lo) st)) st)))
       (max lo (min hi (if (and (exact-integer? lo) (exact-integer? st))
                           (inexact->exact (round r))
                           (/ (round (* r 1e6)) 1e6)))))
     (define (from px)
       (if (and none? (< px (+ tx (/ nx 2)))) #f
           (round-to (+ lo (* (- hi lo) (expt (max 0.0 (min 1.0 (/ (- px tx nx) (- tw nx)))) bend))))))
     (rule dc (+ tx nx) ty (+ tx tw) INK 0.9)
     (when none? (send dc set-pen INK 0.9 'solid) (send dc set-brush PALE 'solid)
       (send dc draw-ellipse (- tx 3) (- ty 3) 6 6))
     (for ([i 11])
       (rule-v dc (+ tx nx (* (- tw nx) (/ i 10.0))) (- ty (if (zero? (modulo i 5)) 4 2)) ty INK 0.7))
     (define hx (at v))
     (flower dc 2 #\O (- hx (/ (flower-w 2 #\O 13) 2)) (- ty 6.5) 13
             (if (or (over? tx (- ty 9) tw 18) (equal? focus id)) RED INK))
     (define (nudge d)
       (set-value! id (cond [(not v) (if (> d 0) (if (eq? id 'year) 1600 lo) #f)]
                            [(and none? (< d 0) (<= v lo)) #f]
                            [else (round-to (+ v (* d st)))]))
       #t)
     (zone! (- tx 6) (- ty 9) (+ tw 12) 18 #:id id #:help help
            #:click (lambda (a b) (focus! id))
            #:drag (lambda (a b) (set-value! id (from a)))
            #:key (lambda (k) (case k [(right up) (nudge 1)] [(left down) (nudge -1)]
                                [(next) (nudge -10)] [(prior) (nudge 10)] [else #f])))
     ;; the figure; where it is a plain number it can be written in
     (define shown (value->text o))
     (if (opt-shown o)
         (txt dc shown (+ x w) (+ y 15) (if v (roman 16) (italic 16)) RED 'right)
         (draw-field dc (list id 'write) shown (- (+ x w) 84) y 84 #:right? #t #:help help
                     #:commit (lambda (s)
                                (define n (string->number (string-trim s)))
                                (cond [(real? n) (set-value! id (round-to (max lo (min hi n))))]
                                      [(and none? (string=? (string-trim s) "")) (set-value! id #f)]))))
     (when (eq? id 'seed)
       (press-word dc "cast another" (+ x llw 20) (+ y 15) (italic 15) RED 'cast
                   (lambda () (set-value! 'seed (add1 (random 9999))))
                   #:help "Draws a new seed, and so a new book by the same men under the same conditions."))
     (+ y 43)]
    [(words)
     (help-zone 42)
     (label)
     (define choices (opt-choices o))
     (draw-field dc id v (+ x 14) (+ y 20) (- w 14 (if choices 34 0)) #:empty (or (opt-none o) "") #:help help
                 #:commit (lambda (s) (set-value! id s)))
     (when choices
       (define hx (- (+ x w) 25))
       (hand dc hx (+ y 24) 12 (if (over? hx (+ y 20) 25 18) RED INK) #:left? #t)
       (focus-mark dc (list id 'next) hx (+ y 34))
       (define (next) (define i (index-of choices (value-of id)))
         (set-value! id (list-ref choices (if i (modulo (add1 i) (length choices)) (random (length choices))))))
       (zone! hx (+ y 18) 27 22 #:id (list id 'next) #:click (lambda (a b) (next)) #:key (presses next)
              #:help "Puts in another name from the trade of the time."))
     (+ y 47)]
    [(men)
     (help-zone 20)
     (label)
     (define rows (opt-choices o))
     (for ([c (in-list rows)] [i (in-naturals)])
       (define cy (+ y 26 (* i 21)))
       (define at (index-of v (car c)))
       (send dc set-pen INK 1.1 'solid) (send dc set-brush PALE 'solid)
       (send dc draw-ellipse (+ x 2) cy 14 14)
       (when at (txt dc (number->string (add1 at)) (+ x 9) (+ cy 11.5) (roman 13) RED 'centre))
       (txt dc (shorten (cdr c) (italic 15) (- w 26)) (+ x 24) (+ cy 12) (italic 15) (if at INK FADED))
       (focus-mark dc (list id (car c)) x (+ cy 12))
       (define (flip) (cond [(and at (> (length v) 1)) (set-value! id (remove (car c) v))]
                            [(not at) (set-value! id (append v (list (car c))))]))
       (zone! x (- cy 3) w 21 #:id (list id (car c)) #:click (lambda (a b) (flip)) #:help help #:key (presses flip)))
     (+ y 38 (* 21 (length rows)))]
    [else y]))

;; --- writing in a line -------------------------------------------------------
(define edit-commit void)
(define (focus! id) (unless (equal? editing id) (stop-editing!)) (set! focus id))
(define (start-editing! id s commit)
  (stop-editing!)
  (set! focus id) (set! editing id) (set! edit-text s) (set! edit-commit commit)
  (set! caret (string-length s)) (set! all-selected? (positive? (string-length s)))
  (refresh))
(define (stop-editing! [keep? #t])
  (when editing
    (define c edit-commit) (define s edit-text)
    (set! editing #f) (set! edit-commit void)
    (when keep? (c s))
    (refresh)))
(define (nearest s f dx)
  (argmin (lambda (i) (abs (- dx (txt-width (substring s 0 i) f)))) (range (add1 (string-length s)))))

(define (draw-field dc id s x y w #:right? [right? #f] #:empty [empty ""] #:commit commit #:help [help #f])
  (define f (roman 16))
  (define now? (equal? editing id))
  (define shown (if now? edit-text s))
  (define by (+ y 15))
  (define tw (txt-width shown f))
  (define before (if now? (txt-width (substring edit-text 0 caret) f) 0))
  (define x* (if right? (- (+ x w) tw) (- x (max 0 (- before (- w 4))))))
  (when now?
    (fill dc (rgb 255 250 234 0.8))
    (send dc draw-rectangle (- x 2) (- by 15) (+ w 4) 20))
  (clipped dc (- x 2) (- by 16) (+ w 4) 24
           (lambda ()
             (when (and now? all-selected? (> tw 0))
               (fill dc (rgb 158 36 22 0.22))
               (send dc draw-rectangle x* (- by 13) tw 17))
             (if (and (string=? shown "") (not now?))
                 (txt dc empty x* by (italic 16) FADED)
                 (txt dc shown x* by f RED))
             (when now? (rule-v dc (+ x* before) (- by 13) (+ by 4) INK 1.2))))
  (unless (and right? (not now?) (not (over? x (- by 15) w 22)))
    (rule dc x (+ by 5) (+ x w) (if now? RED FADED) (if now? 1.3 0.6)))
  (focus-mark dc id x by)
  (define (begin!) (start-editing! id s commit))
  (zone! x (- by 15) w 22 #:id id #:cursor 'ibeam #:help help
         #:click (lambda (a b)
                   (cond [now? (set! all-selected? #f) (set! caret (nearest edit-text f (- a x*))) (refresh)]
                         [else (begin!)]))
         #:key (presses begin!)))

(define (edit-key e)
  (define k (send e get-key-code))
  (define ctl? (and (send e get-control-down) (not (send e get-alt-down))))
  (define n (string-length edit-text))
  (define (clear) (set! edit-text "") (set! caret 0) (set! all-selected? #f))
  (define (put s)
    (when all-selected? (clear))
    (set! edit-text (string-append (substring edit-text 0 caret) s (substring edit-text caret)))
    (set! caret (+ caret (string-length s))))
  (define (go i) (set! all-selected? #f) (set! caret (max 0 (min n i))))
  (define t (send e get-time-stamp))
  (cond
    [ctl?
     (case k
       [(#\a #\u0001) (set! all-selected? #t)]
       [(#\v #\u0016) (put (string-join (string-split (or (send the-clipboard get-clipboard-string t) "")) " "))]
       [(#\c #\u0003) (send the-clipboard set-clipboard-string edit-text t)]
       [(#\x #\u0018) (send the-clipboard set-clipboard-string edit-text t) (clear)]
       [else (void)])]
    [else
     (case k
       [(#\return) (stop-editing!)]
       [(escape) (stop-editing! #f)]
       [(#\tab) (stop-editing!) (move-focus! (if (send e get-shift-down) -1 1))]
       [(#\backspace)
        (cond [all-selected? (clear)]
              [(> caret 0)
               (set! edit-text (string-append (substring edit-text 0 (sub1 caret)) (substring edit-text caret)))
               (set! caret (sub1 caret))])]
       [(#\rubout)
        (cond [all-selected? (clear)]
              [(< caret n)
               (set! edit-text (string-append (substring edit-text 0 caret) (substring edit-text (add1 caret))))])]
       [(left) (go (sub1 caret))] [(right) (go (add1 caret))] [(home) (go 0)] [(end) (go n)]
       [else (when (and (char? k) (or (char-graphic? k) (char=? k #\space))) (put (string k)))])])
  (refresh))

;; --- the foot of the page ----------------------------------------------------
(define (draw-help dc x y w)
  (define s (or trouble help-now notice
                "Rest upon anything to have it explained here. What you change is printed at once; for a long book you may like to pull the bar yourself."))
  (define f (italic 15))
  (define lines (wrap s f (- w 16)))
  (define shown (if (> (length lines) 4)
                    (append (take lines 3) (list (shorten (string-append (fourth lines) " …") f (- w 16))))
                    lines))
  (txt dc (if trouble "†" "*") (+ x 2) (+ y 18) (roman 15) RED)
  (for ([l (in-list shown)] [i (in-naturals)])
    (txt dc l (+ x 14) (+ y 18 (* i 17)) f (if trouble RED INK))))

(define (draw-bar dc x y w)
  (define bw (- w 128)) (define h 44)
  (define waiting? (and wanted? (not press-ready?)))
  (define busy? (or job-running waiting?))
  (define hot? (over? x y bw h))
  (fill dc (cond [busy? (rgb 92 70 52)] [hot? (rgb 134 26 14)] [else RED]))
  (send dc draw-rectangle x y bw h)
  (send dc set-brush "black" 'transparent) (send dc set-pen PAPER 0.9 'solid)
  (send dc draw-rectangle (+ x 3) (+ y 3) (- bw 6) (- h 6))
  (define s (cond [job-running (string-append (if exporting "Sending out: " "At press: ") stage "…")]
                  [waiting? "Making ready…"]
                  [else "Pull the Bar"]))
  (define tw (txt dc s (+ x (/ bw 2)) (+ y (if busy? 27 29)) (if busy? (italic 17) (roman 24)) PAPER 'centre))
  (unless busy?
    (hand dc (- (+ x (/ bw 2)) (/ tw 2) 46) (+ y 14) 15 PAPER)
    (hand dc (+ (+ x (/ bw 2)) (/ tw 2) 16) (+ y 14) 15 PAPER #:left? #t))
  (when (and kb-focus? (equal? focus 'pull))
    (send dc set-pen INK 2 'solid) (send dc set-brush "black" 'transparent)
    (send dc draw-rectangle (- x 2) (- y 2) (+ bw 4) (+ h 4)))
  (define (go) (if job-running (leave-off!) (begin (stop-editing!) (pull!))))
  (zone! x y bw h #:id 'pull #:click (lambda (a b) (go)) #:key (presses go)
         #:help (if job-running "Press again to leave off."
                    "Sets the copy, works off the edition, gathers and sews the copies, and puts the first into your hands."))
  ;; printing as you go
  (define tx (+ x bw 12))
  (send dc set-pen INK 1.1 'solid) (send dc set-brush PALE 'solid)
  (send dc draw-rectangle tx (+ y 5) 13 13)
  (when live? (tick-mark dc tx (+ y 5)))
  (txt dc "Print as I turn" (+ tx 19) (+ y 16) (italic 15) INK)
  (txt dc "the controls" (+ tx 19) (+ y 32) (italic 15) INK)
  (focus-mark dc 'live tx (+ y 16))
  (define (flip) (set! live? (not live?)) (save-settings!) (refresh))
  (zone! tx y 116 40 #:id 'live #:click (lambda (a b) (flip)) #:key (presses flip)
         #:help "Prints the book again as soon as a control is let go. For a long book you may like to turn it off, and pull the bar when you are ready."))

;; --- the key to the marks ----------------------------------------------------
(define KIND-NAMES
  (hash "habit" "The workman's own spelling" "justification" "To fill out the line"
        "misreading" "The copy misread" "pointing" "A stop mistaken" "capital" "A capital of his own"
        "pointing-habit" "His own pointing" "omission" "Words left out" "dittography" "Words set twice"
        "transposition" "Words transposed" "spacing" "Spacing mistaken" "resumption" "The place lost"
        "division" "Divided at the line's end" "foul-case" "From the wrong box"
        "substitution" "One sort for want of another" "sort-wanting" "No sort to be had"
        "press-variant" "The copies differ" "house-style" "The corrector's preparation"
        "copy" "As the copy has it"))
(define (kind-of id) (findf (lambda (k) (string=? (deviation-kind-id k) id)) DEVIATION-KINDS))
(define (kind-color id [a 1.0])
  (define k (kind-of id))
  (define ink (and k (deviation-kind-ink k)))
  (if ink
      (apply rgb (append (map string->number (string-split ink ",")) (list a)))
      (rgb 60 50 40 a)))

(define (draw-legend dc x y w)
  (define ks (filter deviation-kind-class DEVIATION-KINDS))
  (txt dc "The departures, and how many words of each:" x (+ y 16) (roman 16) INK)
  (for ([k (in-list ks)] [i (in-naturals)])
    (define id (deviation-kind-id k))
    (define cy (+ y 39 (* i 20)))
    (define off? (and (member id hidden-kinds) #t))
    (define n (hash-ref kind-count id 0))
    (fill dc (kind-color id (if off? 0.2 0.9)))
    (send dc draw-rectangle (+ x 14) (- cy 3) 26 3.5)
    (txt dc (hash-ref KIND-NAMES id id) (+ x 50) cy (italic 15.5) (if off? FADED INK))
    (txt dc (number->string n) (+ x w) cy (roman 15.5) (if (zero? n) FADED RED) 'right)
    (focus-mark dc (list 'kind id) (+ x 12) cy)
    (define (flip)
      (set! hidden-kinds (if off? (remove id hidden-kinds) (cons id hidden-kinds)))
      (set-value! 'marks #t) (refresh))
    (zone! x (- cy 14) w 20 #:id (list 'kind id) #:click (lambda (a b) (flip)) #:key (presses flip)
           #:help (string-append (first-sentence (deviation-kind-desc k)) " Press to shew or hide it.")))
  (+ y 36 (* 20 (length ks))))

(define (draw-send dc x y w)
  (define c (+ x (/ w 2)))
  (press-word dc "Choose a folder, and send it out" c (+ y 24) (roman 19) RED 'send export! #:align 'centre
              #:help "The record (TEI) and the account are always written with the rest.")
  (press-word dc "Take a likeness of this leaf" c (+ y 52) (italic 16) RED 'likeness save-leaf! #:align 'centre
              #:help "Saves the right-hand leaf now open as a picture, with its ink and paper, at 300 dots to the inch.")
  (+ y 62))

;; ---------------------------------------------------------------------------
;; The right hand: the book and what can be learnt of it
;; ---------------------------------------------------------------------------
(define VIEWS '((book . "The Book") (sheet . "The Sheet") (case . "The Case")
                (copies . "The Copies") (account . "The Account")))
(define VIEW-HELP
  (hash 'book "The copy you hold, opened. Turn the leaf with the arrows or the wheel, go closer with the wheel and Ctrl, and rest upon a word to learn its history."
        'sheet "One side of a sheet as it came off the press, before folding; or the forme of type that printed it."
        'case "The boxes of the case, with how often each sort was printed in this book, and every damaged letter that can be known again."
        'copies "Where the copies disagree, and which has which reading."
        'account "What the bibliographer makes of it, working from the book alone, and how far that is right."))
(define (look-at! v) (set! view v) (set! side-scroll 0.0) (refresh))

(define (draw-right dc W H)
  (define x LW) (define w (- W LW))
  (draw-table dc x 0 w H)
  (define top 54) (define h (- H 104))
  (cond
    [(not rec) (draw-waiting dc x w H)]
    [else
     (case view
       [(book) (draw-book dc x top w h)]
       [(sheet) (draw-forme dc x top w h)]
       [(case) (draw-case dc x top w h)]
       [(copies) (draw-copies dc x top w h)]
       [(account) (draw-account dc x top w h)])
     (draw-labels dc x w)
     (draw-foot dc x w H)
     (when (and job-running (> (- (current-inexact-milliseconds) job-started) 900))
       (draw-at-press dc (- W 214) 64))])
  ;; a shade where the directions lie over the table
  (send dc set-pen "black" 0 'transparent)
  (for ([i 12])
    (send dc set-brush (rgb 0 0 0 (* 0.015 (- 12 i))) 'solid)
    (send dc draw-rectangle x 0 (+ i 1) H)))

(define (draw-labels dc x w)
  (define f (roman 18))
  (define gap 30)
  (define tw (+ (for/sum ([v (in-list VIEWS)]) (txt-width (cdr v) f)) (* gap (sub1 (length VIEWS)))))
  (define bx (+ x (/ (- w tw 48) 2)))
  (slip dc bx 10 (+ tw 48) 34 7)
  (for/fold ([vx (+ bx 24)] #:result (void)) ([v (in-list VIEWS)] [i (in-naturals)])
    (define vw (txt-width (cdr v) f))
    (define on? (eq? (car v) view))
    (define hot? (over? (- vx 8) 12 (+ vw 16) 30))
    (txt dc (cdr v) vx 33 f (cond [on? RED] [hot? INK] [else DIM]))
    (when (or on? hot?) (rule dc vx 37.5 (+ vx vw) (if on? RED INK) (if on? 1.4 0.6)))
    (when (> i 0) (flower dc 2 #\C (- vx (/ gap 2) 3.5) 24 7 INK))
    (focus-mark dc (list 'view (car v)) vx 33)
    (define (go) (look-at! (car v)))
    (zone! (- vx 10) 10 (+ vw 20) 34 #:id (list 'view (car v)) #:click (lambda (a b) (go))
           #:help (hash-ref VIEW-HELP (car v)) #:key (presses go))
    (+ vx vw gap)))

;; The bar is drawn over, held, and let back.
(define (pull-phase)
  (define c (* 0.00055 (current-inexact-milliseconds)))
  (define t (- c (floor c)))
  (cond [(< t 0.35) (sqr (/ t 0.35))] [(< t 0.5) 1.0] [(< t 0.85) (- 1 (/ (- t 0.5) 0.35))] [else 0.0]))

(define (draw-waiting dc x w H)
  (define pw 420) (define ph (min (- H 60) 620))
  (define px (+ x (/ (- w pw) 2))) (define py (/ (- H ph) 2))
  (define cx (+ px (/ pw 2)))
  (slip dc px py pw ph 3)
  (flower-band dc 2 "N" (+ px 30) (+ py 22) (- pw 60) 22 INK)
  (draw-press dc (+ px (/ (- pw 330) 2)) (+ py 66) 1.1
              (if (or job-running (not press-ready?)) (pull-phase) 0.0))
  (txt dc (cond [trouble "The press has stopped"] [job-running "The first sheets are at press"]
                [(not press-ready?) "The press is making ready"] [else "The press stands idle"])
       cx (+ py 468) (roman 25) (if trouble RED INK) 'centre)
  (for ([l (wrap (or trouble "Loading the engine takes some seconds when the window is first opened. After that a short piece prints at once.")
                 (italic 16) (- pw 90))]
        [i (in-naturals)])
    (txt dc l cx (+ py 494 (* i 19)) (italic 16) INK 'centre))
  (when (> ph 590) (tailpiece dc cx (+ py ph -42) 16 RED)))

(define (draw-at-press dc x y)
  (slip dc x y 196 246 5)
  (draw-press dc (+ x 23) (+ y 14) 0.5 (pull-phase))
  (txt dc "At press" (+ x 98) (+ y 204) (roman 19) RED 'centre)
  (txt dc (format "~a seconds" (exact-floor (/ (- (current-inexact-milliseconds) job-started) 1000)))
       (+ x 98) (+ y 224) (italic 15) INK 'centre))

;; --- the slip at the foot ------------------------------------------------------
(define (last-opening) (quotient (length (record-pages rec)) 2))
(define (can-turn? d)
  (and rec
       (case view
         [(book) (<= 0 (+ opening d) (last-opening))]
         [(sheet) (<= 0 (+ forme-i d) (sub1 (length formes)))]
         [(account) (<= 0 (+ account-part d) (sub1 (length (the-account))))]
         [else #f])))
(define (turn! d)
  (when (can-turn? d)
    (case view
      [(book) (set! opening (+ opening d)) (set! pan-y 0.0) (set! flash #f)]
      [(sheet) (set! forme-i (+ forme-i d))]
      [(account) (set! account-part (+ account-part d)) (set! side-scroll 0.0)])
    (refresh)))
(define (opening-pages)
  (define n (length (record-pages rec)))
  (define l (sub1 (* 2 opening))) (define r (* 2 opening))
  (values (and (<= 0 l) (< l n) l) (and (< r n) r)))

(define (take-around xs i n)
  (if (<= (length xs) n) xs
      (take (drop xs (max 0 (min (- (length xs) n) (- i (quotient n 2))))) n)))

(define (draw-foot dc x w H)
  (define y (- H 44)) (define h 34) (define by (+ y 23))
  (define f (roman 17)) (define g (italic 16))
  (define s0
    (case view
      [(book) (define-values (l r) (opening-pages))
              (string-join (map (lambda (i) (leafpage-sig (page-at i))) (filter values (list l r))) " and ")]
      [(sheet) (list-ref formes forme-i)]
      [(account) (format "part ~a of ~a" (add1 account-part) (length (the-account)))]
      [else #f]))
  (define note
    (case view
      [(case) "Press a box to see its damaged letters."]
      [(copies) (if (null? variants) "Every copy agrees." "Press a line to be taken to the place.")]
      [else #f]))
  (define copies (record-copies rec))
  (define show-copies (if (memq view '(book sheet)) (take-around copies copy-i 12) '()))
  (define cw (if (null? show-copies) 0 (+ 56 (* 19 (length show-copies)))))
  (define zw (case view [(book) 118] [(sheet) 118] [else 0]))
  (define nw (if s0 (max 210 (+ 96 (txt-width s0 f))) 0))
  (define tw (+ nw cw zw (if note (+ 40 (txt-width note g)) 0)))
  (define bx (+ x (/ (- w tw) 2)))
  (slip dc bx y tw h 9)
  (when note (txt dc note (+ bx (/ tw 2)) by g INK 'centre))
  (when s0
    (txt dc s0 (+ bx (/ nw 2)) by f INK 'centre)
    (for ([d '(-1 1)])
      (define hx (if (= d -1) (+ bx 14) (- (+ bx nw) 38)))
      (hand dc hx (- by 11) 12
            (cond [(not (can-turn? d)) (rgb 112 90 66 0.35)] [(over? (- hx 6) y 36 h) RED] [else INK])
            #:left? (= d -1))
      (when (and kb-focus? (equal? focus (list 'turn d))) (rule dc hx (+ by 6) (+ hx 24) RED 1.5))
      (zone! (- hx 6) y 36 h #:id (list 'turn d) #:click (lambda (a b) (turn! d)) #:key (presses (lambda () (turn! d)))
             #:help (if (= d 1) "Onward. The right arrow key does the same." "Back. The left arrow key does the same."))))
  (unless (null? show-copies)
    (define cx (+ bx nw 6))
    (txt dc "Copy" cx by g INK)
    (for ([c (in-list show-copies)] [i (in-naturals)])
      (define lx (+ cx 44 (* i 19)))
      (define on? (equal? c (the-copy)))
      (txt dc (copy-letter c) (+ lx 5) by f (cond [on? RED] [(over? (- lx 4) y 19 h) INK] [else FADED]) 'centre)
      (when (or on? (and kb-focus? (equal? focus (list 'copy c))))
        (rule dc lx (+ by (if on? 4 7)) (+ lx 10) RED 1.4))
      (define i* (index-of copies c))
      (define (go) (set! copy-i i*) (refresh))
      (zone! (- lx 4) y 19 h #:id (list 'copy c) #:click (lambda (a b) (go)) #:key (presses go)
             #:help (string-append (list-ref (record-copy-notes rec) i*) "."))))
  (define zx (+ bx nw cw 14))
  (case view
    [(book)
     (press-word dc "–" zx by (roman 20) RED 'smaller (lambda () (zoom-by! 0.8 #f #f)) #:help "Draws back.")
     (txt dc (format "× ~a" (real->decimal-string zoom 1)) (+ zx 42) by f INK 'centre)
     (zone! (+ zx 22) y 40 h #:click (lambda (a b) (whole!)) #:help "Press to see the whole opening again.")
     (press-word dc "+" (+ zx 72) by (roman 20) RED 'larger (lambda () (zoom-by! 1.25 #f #f))
                 #:help "Goes closer. The wheel does it too, with Ctrl held down.")]
    [(sheet)
     (press-word dc (if metal? "see the sheet" "see the metal") zx by g RED 'metal
                 (lambda () (set! metal? (not metal?)) (refresh))
                 #:help "The sheet is what the press printed. The metal is the forme that printed it, which reads the wrong way round.")]))

;; --- the book -------------------------------------------------------------------
(define book-at #f)     ; (list scale left-x right-x top left right), for finding words
(define scale-now 1.0)
(define (whole!) (set! zoom 1.0) (set! pan-x 0.0) (set! pan-y 0.0) (refresh))

(define (put-bitmap dc bm x y w h)
  (define t (send dc get-transformation))
  (send dc translate x y)
  (send dc scale (/ w (send bm get-width)) (/ h (send bm get-height)))
  (send dc draw-bitmap bm 0 0)
  (send dc set-transformation t))

(define (draw-book dc x y w h)
  (define lw (record-leaf-w rec)) (define lh (record-leaf-h rec))
  (define fit (min (/ (- w 70) (* 2 lw)) (/ (- h 26) lh)))
  (define s (* fit zoom))
  (define b scale-now)
  (define (snap v) (/ (round (* v b)) b))
  ;; the type is drawn afresh at every size up to a limit, and stretched past it
  (define ppm (min 13.0 (/ (round (* s b 50)) 50.0)))
  (define pw (* s lw)) (define ph (* s lh))
  (define px (snap (+ x (/ w 2) pan-x)))
  (define py (snap (+ y (/ (- h ph) 2) pan-y)))
  (define-values (l r) (opening-pages))
  (clipped
   dc x 0 w (+ y h 60)
   (lambda ()
     ;; the boards
     (define x0 (if l (- px pw) px)) (define x1 (if r (+ px pw) px))
     (shadow-box dc (- x0 9) (- py 8) (+ (- x1 x0) 18) (+ ph 16) 16)
     (send dc set-pen (rgb 24 12 8) 1 'solid) (send dc set-brush (rgb 74 40 26) 'solid)
     (send dc draw-rounded-rectangle (- x0 9) (- py 8) (+ (- x1 x0) 18) (+ ph 16) 3)
     (send dc set-pen (rgb 188 150 84 0.5) 0.8 'solid) (send dc set-brush "black" 'transparent)
     (send dc draw-rectangle (- x0 6) (- py 5) (+ (- x1 x0) 12) (+ ph 10))
     ;; the leaves under these
     (define (edges left? count)
       (for ([i (in-range (max 0 (min 5 count)) 0 -1)])
         (send dc set-pen (rgb 120 98 66) 0.6 'solid) (send dc set-brush (rgb 222 208 176) 'solid)
         (send dc draw-rectangle (if left? (- px pw (* i 1.1)) px) (+ py (* 0.2 i)) (+ pw (* i 1.1)) ph)))
     (when l (edges #t (sub1 opening)))
     (when r (edges #f (- (last-opening) opening 1)))
     (define (put i lx)
       (define bm (leaf-bitmap i ppm))
       (cond [bm (put-bitmap dc bm lx py pw ph)]
             [else (fill dc PAPER) (send dc draw-rectangle lx py pw ph)])
       (overlay dc i lx py s))
     (when l (put l (- px pw)))
     (when r (put r px))
     ;; the fall of the paper into the gutter
     (define depth (* 0.16 pw))
     (for ([side '(-1 1)] [there? (list l r)] #:when there?)
       (send dc set-pen "black" 0 'transparent)
       (send dc set-brush
             (new brush% [gradient (new linear-gradient% [x0 px] [y0 0] [x1 (+ px (* side depth))] [y1 0]
                                        [stops (list (list 0 (rgb 60 36 16 0.42)) (list 0.25 (rgb 60 36 16 0.16))
                                                     (list 1 (rgb 60 36 16 0.0)))])]))
       (send dc draw-rectangle (if (= side 1) px (- px depth)) py depth ph))))
  (set! book-at (list s (- px pw) px py l r))
  (zone! x y w h #:cursor 'arrow
         #:drag (lambda (a b)
                  (when (and drag-from (> zoom 1.0))
                    (set! pan-x (+ (third drag-from) (- a (first drag-from))))
                    (set! pan-y (+ (fourth drag-from) (- b (second drag-from)))) (refresh))))
  ;; what befell the word under the hand
  (define hit (and (not drag-zone) (over? x y w h) (word-under mx my)))
  (when hit (gloss dc hit x y w h)))

(define (word-under ax ay)
  (define-values (s lx rx py l r) (apply values book-at))
  (define right? (and r (>= ax rx)))
  (define i (if right? r l)) (define ox (if right? rx lx))
  (and i
       (let* ([p (page-at i)] [g (page-geometry rec p)]
              [ux (/ (- ax ox) s)] [uy (/ (- ay py) s)]
              [li (exact-floor (/ (- uy (geom-y0 g)) (geom-pitch g)))])
         (for/or ([c (in-list (leafpage-columns p))] [ci (in-naturals)])
           (and (< -1 li (length c))
                (for/or ([w (in-list (tline-words (list-ref c li)))])
                  (define-values (bx by bw bh) (word-box g ci li w))
                  (and (<= bx ux (+ bx bw)) (list p w ox py s g ci li))))))))

(define (overlay dc i lx py s)
  (define p (page-at i))
  (define g (page-geometry rec p))
  (define marks? (value-of 'marks))
  (define rings? (and (value-of 'damage-marks) (eq? (value-of 'letters) 'set)))
  (define numbers? (value-of 'numbers))
  (define em (* s (geom-em g)))
  (when (or marks? rings? numbers? (and flash (= (first flash) i)))
    (for* ([(c ci) (in-parallel (leafpage-columns p) (in-naturals))]
           [(l li) (in-parallel c (in-naturals))])
      (when (and numbers? (zero? (modulo (add1 li) 5)))
        (define right? (= ci (sub1 (geom-ncols g))))
        (txt dc (number->string (add1 li))
             (+ lx (* s (if right? (+ (geom-x0 g) (geom-type-w g) (* 1.2 (geom-em g)))
                            (- (geom-x0 g) (* 1.2 (geom-em g))))))
             (+ py (* s (+ (geom-y0 g) (* (geom-pitch g) (+ li 0.76)))))
             (italic (max 8 (* 0.8 em))) RED (if right? 'left 'right)))
      (for ([w (in-list (tline-words l))])
        (define-values (bx by bw bh) (word-box g ci li w))
        (define X (+ lx (* s bx))) (define Y (+ py (* s by)))
        (define W (* s bw)) (define HH (* s bh))
        (when (and marks? (not (member (wd-cause w) '("copy" "house-style")))
                   (not (member (wd-cause w) hidden-kinds)))
          (fill dc (kind-color (wd-cause w) 0.16))
          (send dc draw-rectangle X Y W HH)
          (fill dc (kind-color (wd-cause w) 0.95))
          (send dc draw-rectangle X (+ Y (* 0.9 HH)) W (max 1.2 (* em 0.09))))
        (when (and rings? (pair? (word-sorts w (the-copy))))
          (define sp (letter-spans (wd-glyph w) (wd-italic? w)))
          (send dc set-pen RED (max 0.8 (* 0.06 em)) 'solid) (send dc set-brush "black" 'transparent)
          (for ([q (in-list (wd-sorts w))] #:when (< (sort-ref-index q) (length sp)))
            (define a (list-ref sp (sort-ref-index q)))
            (send dc draw-ellipse (- (+ X (* W (/ (+ (car a) (cdr a)) 2))) (* 0.5 em)) (+ Y (* 0.05 em)) em em)))
        (when (and flash (eq? (second flash) w))
          (send dc set-pen RED 2 'solid) (send dc set-brush (rgb 158 36 22 0.14) 'solid)
          (send dc draw-rounded-rectangle (- X 4) (- Y 2) (+ 8 W) (+ 4 HH) 4))))))

(define (damage-name d)
  (string-trim (hash-ref (record-damage-names rec) d d) #px"[. ]+"))
(define (listed xs)
  (cond [(null? (cdr xs)) (format "Copy ~a reads" (car xs))]
        [(> (length xs) 9) (format "Copies ~a and ~a more read" (string-join (take xs 8) ", ") (- (length xs) 8))]
        [else (format "Copies ~a and ~a read" (string-join (drop-right xs 1) ", ") (last xs))]))

;; The history of one word, on a slip laid beside it.
(define (gloss dc hit x y w h)
  (define-values (p wd ox py s g ci li) (apply values hit))
  (define-values (bx by bw bh) (word-box g ci li wd))
  (define X (+ ox (* s bx))) (define Y (+ py (* s by)))
  (rule dc X (+ Y (* s bh)) (+ X (* s bw)) RED 1)
  (define-values (shown mine?) (word-in-copy wd (the-copy) 'set))
  (define W 300) (define f (italic 15.5))
  (define cause (wd-cause wd))
  (define note (wd-note wd))
  (define pieces
    (for/list ([q (in-list (word-sorts wd (the-copy)))]
               #:when (< (sort-ref-index q) (string-length (wd-glyph wd))))
      (define c (string-ref (wd-glyph wd) (sort-ref-index q)))
      (define n (length (caddr (hash-ref (hash-ref sort-pieces c) (sort-ref-id q)))))
      (format "The ~a: ~a (type ~a~a)." c (uncap (damage-name (sort-ref-damage q)))
              (sort-ref-id q) (if (> n 1) (format ", seen ~a times in the book" n) ""))))
  (define reads
    (for/list ([r (in-list (wd-readings wd))] #:when (pair? (reading-copies r)))
      (format "~a “~a”." (listed (map copy-letter (reading-copies r))) (reading-text r))))
  (define paras
    (append (cond [(not (string=? note "")) (list (first-up (string-append (string-trim note #px"[. ]+") ".")))]
                  [(string=? cause "copy") '()]
                  [else (list (first-sentence (let ([k (kind-of cause)]) (if k (deviation-kind-desc k) ""))))])
            reads pieces
            (if (string=? (wd-modern wd) (wd-plain wd)) '() (list (format "Now spelt “~a”." (wd-modern wd))))))
  (define head (cond [(not (string=? cause "copy")) (hash-ref KIND-NAMES cause cause)]
                     [(null? paras) "As the copy has it"]
                     [else ""]))
  (define lines (append* (map (lambda (p) (wrap p f (- W 32))) paras)))
  (define top (if (string=? head "") 52 70))
  (define H (+ top (* 18 (length lines)) 24))
  (define gx (max (+ x 8) (min (- (+ x w) W 8) (- (+ X (* s bw 0.5)) (/ W 2)))))
  (define below (+ Y (* s bh) 12))
  (define gy (if (< (+ below H) (+ y h 20)) below (- Y H 10)))
  (slip dc gx gy W H 13)
  (txt dc shown (+ gx (/ W 2)) (+ gy 33) ((if (wd-italic? wd) italic roman) 27) INK 'centre)
  (unless (string=? head "")
    (txt dc head (+ gx (/ W 2)) (+ gy 54) (roman 16) (if (string=? cause "copy") FADED RED) 'centre))
  (for ([l (in-list lines)] [i (in-naturals)]) (txt dc l (+ gx 16) (+ gy top 4 (* 18 i)) f INK))
  (txt dc (format "sig. ~a, line ~a, set by ~a" (leafpage-sig p) (add1 li) (leafpage-compositor p))
       (+ gx (- W 14)) (+ gy H -10) (italic 13.5) FADED 'right))

(define (zoom-by! k ax ay)
  (define new (max 1.0 (min 6.0 (* zoom k))))
  (define r (/ new zoom))
  (define-values (W H) (send canvas get-client-size))
  (define cx (+ LW (/ (- W LW) 2))) (define cy (+ 54 (/ (- H 104) 2)))
  (define dx (- (or ax cx) cx pan-x)) (define dy (- (or ay cy) cy pan-y))
  (set! pan-x (- pan-x (* dx (- r 1)))) (set! pan-y (- pan-y (* dy (- r 1))))
  (set! zoom new)
  (when (<= zoom 1.001) (whole!))
  (refresh))

;; --- the sheet ------------------------------------------------------------------
;; Where each page of a forme falls, reading the printed side of the sheet: rows
;; from the top, the upper standing on their heads. Outer and inner formes must
;; back one another, and the half-sheet, worked and turned, must back itself;
;; check.rkt holds them to it.
(define PLANS
  (hash 2 '(((5 4) (8 1)) ((3 6) (2 7)) ((3 2) (4 1)))
        3 '(((5 12 13 4) (8 9 16 1)) ((3 14 11 6) (2 15 10 7)) ((3 6 5 4) (2 7 8 1)))))
(define (page-number p)
  (define m (regexp-match #px"([0-9]+)([rv])$" (leafpage-sig p)))
  (if m (+ (* 2 (sub1 (string->number (cadr m)))) (if (string=? (caddr m) "r") 1 2)) 0))
;; -> (list upper lower), and whether the places are known
(define (forme-plan pages folds)
  (define ns (map page-number pages))
  (define t (findf (lambda (t) (equal? (sort (append* t) <) (sort ns <))) (hash-ref PLANS folds '())))
  (define (page n) (for/first ([p (in-list pages)] [m (in-list ns)] #:when (= m n)) p))
  (define (recto? p) (regexp-match? #rx"r$" (leafpage-sig p)))
  (cond
    [t (values (map (lambda (row) (map page row)) t) #t)]
    [(and (= folds 1) (= (length pages) 2) (= 1 (count recto? pages)))
     (values (list '() (append (filter (lambda (p) (not (recto? p))) pages) (filter recto? pages))) #t)]
    [else (values (list '() pages) #f)]))

(define (go-to-page! i [w #f])
  (set! view 'book) (set! opening (quotient (add1 i) 2))
  (set! flash (and w (list i w)))
  (whole!))

(define (draw-forme dc x y w h)
  (define name (list-ref formes forme-i))
  (define ps (filter (lambda (p) (string=? (leafpage-forme p) name)) (record-pages rec)))
  (define-values (plan known?) (forme-plan ps (folds)))
  (define cols (apply max 1 (map length plan)))
  (define rows (if (null? (first plan)) 1 2))
  (define lw (record-leaf-w rec)) (define lh (record-leaf-h rec))
  (define side 250)
  (define s (min (/ (- w side 60) (* cols lw)) (/ (- h 24) (* rows lh))))
  (define ppm (/ (round (* s scale-now 50)) 50.0))
  (define pw (* s lw)) (define ph (* s lh))
  (define SW (* cols pw)) (define SH (* rows ph))
  (define X (+ x (/ (- w side SW) 2))) (define Y (+ y (/ (- h SH) 2)))
  (shadow-box dc X Y SW SH 12)
  (when metal?
    (send dc set-pen (rgb 20 18 16) 1 'solid) (send dc set-brush (rgb 46 44 40) 'solid)
    (send dc draw-rectangle (- X 10) (- Y 10) (+ SW 20) (+ SH 20)))
  (for ([row (in-list plan)] [ri (in-naturals)])
    (for ([p (in-list row)] [ci (in-naturals)])
      (define i (hash-ref page-of (leafpage-sig p)))
      (define px (+ X (* pw (if metal? (- cols 1 ci) ci))))
      (define py (+ Y (* ph (if (= rows 1) 0 ri))))
      (define bm (leaf-bitmap i ppm metal?))
      (define t (send dc get-transformation))
      (send dc translate (+ px (/ pw 2)) (+ py (/ ph 2)))
      (when (and (= rows 2) (= ri 0)) (send dc rotate pi))
      (when metal? (send dc scale -1 1))
      (cond [bm (put-bitmap dc bm (- (/ pw 2)) (- (/ ph 2)) pw ph)]
            [else (fill dc (if metal? (rgb 50 48 44) PAPER))
                  (send dc draw-rectangle (- (/ pw 2)) (- (/ ph 2)) pw ph)])
      (send dc set-transformation t)
      (when (over? px py pw ph)
        (send dc set-brush "black" 'transparent) (send dc set-pen RED 2 'solid)
        (send dc draw-rectangle px py pw ph))
      (zone! px py pw ph #:click (lambda (a b) (go-to-page! i))
             #:help (format "Sig. ~a, set by Compositor ~a. Press to open the book there." (leafpage-sig p) (leafpage-compositor p)))))
  ;; the folds
  (unless metal?
    (send dc set-pen (rgb 60 40 20 0.35) 0.8 'short-dash)
    (for ([i (in-range 1 cols)]) (send dc draw-line (+ X (* i pw)) Y (+ X (* i pw)) (+ Y SH)))
    (when (= rows 2) (send dc draw-line X (+ Y ph) (+ X SW) (+ Y ph))))
  ;; the account of it
  (define (here? v) (string=? (leafpage-forme (car v)) name))
  (define nv (count here? variants))
  (define dam (for/sum ([v (in-list words-all)] #:when (here? v)) (length (wd-sorts (cadddr v)))))
  (define rules (sort (remove-duplicates (append* (map (lambda (p) (map ruleinfo-id (leafpage-rules p))) ps))) string<?))
  (define paras
    (filter values
            (list (format "~a pages: ~a." (first-up (number-word (length ps))) (string-join (map leafpage-sig ps) ", "))
                  (format "Set by Compositor ~a." (string-join (remove-duplicates (map leafpage-compositor ps)) " and "))
                  (and (not known?) "Some of its leaves are bound elsewhere, so its pages are shewn side by side and not in their places.")
                  (if (zero? nv)
                      "The copies agree here. Either it was never proofed, or nothing was found to mend, or none of these copies took a sheet of the other state."
                      (format "Altered while it was printing. ~a ~a between the copies."
                              (first-up (number-word nv)) (if (= 1 nv) "word differs" "words differ")))
                  (format "~a damaged ~a that could be known again."
                          (first-up (number-word dam)) (if (= dam 1) "letter" "letters"))
                  (and (pair? rules) (format "Its rules are ~a. Where they are found again, the same skeleton was used." (string-join rules ", "))))))
  (define f (italic 15.5))
  (define nx (- (+ x w) side 10)) (define nw (- side 14))
  (define lines (add-between (map (lambda (p) (wrap p f (- nw 32))) paras) '("") ))
  (define flat (append* lines))
  (define (gap? l) (string=? l ""))
  (define nh (+ 84 (for/sum ([l (in-list flat)]) (if (gap? l) 8 18))))
  (define ny (+ y (/ (- h nh) 2)))
  (slip dc nx ny nw nh 21)
  (txt dc (if metal? "The Forme" "The Sheet") (+ nx (/ nw 2)) (+ ny 32) (roman 23) RED 'centre)
  (flower-band dc 2 "PQ" (+ nx 30) (+ ny 41) (- nw 60) 9 INK)
  (for/fold ([yy (+ ny 72)] #:result (void)) ([l (in-list flat)])
    (cond [(gap? l) (+ yy 8)] [else (txt dc l (+ nx 16) yy f INK) (+ yy 18)])))

;; --- the case -------------------------------------------------------------------
(define (draw-case dc x y w h)
  (define side 268)
  (define cw (- w side 46)) (define X (+ x 18))
  (define most (for/fold ([m 1]) ([n (in-hash-values sort-count)]) (max m n)))
  (define uh (* 0.52 (- h 16))) (define lh (- h 16 uh))
  (define (wood x y w h)
    (shadow-box dc x y w h 8)
    (send dc set-pen (rgb 30 16 8) 1.5 'solid) (send dc set-brush (rgb 98 66 40) 'solid)
    (send dc draw-rectangle x y w h))
  (define (box c bx by bw bh)
    (define n (hash-ref sort-count c 0))
    (define pieces (hash-count (hash-ref sort-pieces c (hash))))
    (define on? (eqv? c case-char))
    (define (go) (set! case-char c) (set! side-scroll 0.0) (refresh))
    ;; the fuller it was worked, the more the box is begrimed
    (define k (* 0.75 (expt (/ n most) 0.45)))
    (define (tone a b) (exact-round (- a (* k b))))
    (send dc set-pen (if (or on? (over? bx by bw bh)) RED (rgb 52 30 16)) (if on? 2.2 1) 'solid)
    (send dc set-brush (rgb (tone 232 72) (tone 216 84) (tone 184 92)) 'solid)
    (send dc draw-rectangle (+ bx 2) (+ by 2) (- bw 4) (- bh 4))
    (txt dc (string c) (+ bx (/ bw 2)) (+ by (* 0.54 bh)) (roman (max 12 (min 30 (* 0.46 bh))))
         (if (zero? n) (rgb 60 40 24 0.55) INK) 'centre)
    (when (> bh 34)
      (txt dc (number->string n) (+ bx (/ bw 2)) (+ by bh -7) (italic 13.5) (rgb 50 32 18) 'centre))
    (when (> pieces 0) (fill dc RED) (send dc draw-ellipse (+ bx bw -12) (+ by 6) 5 5))
    (when (and kb-focus? (equal? focus (list 'box c))) (hand dc (+ bx 5) (+ by 6) 8 RED))
    (zone! bx by bw bh #:id (list 'box c) #:click (lambda (a b) (go)) #:key (presses go)
           #:help (format "The sort ~a: printed ~a, from ~a that can be known again by damage." c
                          (if (= n 1) "once" (format "~a times" n)) (if (= pieces 1) "one type" (format "~a types" pieces)))))
  (define (grid rows gx gy gw gh)
    (define bw (/ gw (apply max (map length rows)))) (define bh (/ gh (length rows)))
    (for ([row (in-list rows)] [r (in-naturals)])
      (for ([c (in-list row)] [k (in-naturals)] #:when c)
        (box c (+ gx (* k bw)) (+ gy (* r bh)) bw bh))))
  (define ly (+ y 8 uh))
  (define half (/ (- cw 24) 2))
  (wood X (+ y 4) cw (- uh 4))
  (grid UPPER-CASE-LAY (+ X 6) (+ y 10) (- cw 12) (- uh 16))
  (wood X (+ ly 4) cw (- lh 4))
  (grid LOWER-CASE-LEFT (+ X 6) (+ ly 10) half (- lh 16))
  (grid LOWER-CASE-RIGHT (+ X 18 half) (+ ly 10) half (- lh 16))
  ;; the damaged types of the box chosen
  (define nx (+ X cw 14)) (define nw side) (define ny (+ y 4)) (define nh (- h 8))
  (define mid (+ nx (/ nw 2)))
  (slip dc nx ny nw nh 27)
  (txt dc (string case-char) mid (+ ny 62) (roman 64) RED 'centre)
  (define n (hash-ref sort-count case-char 0))
  (txt dc (if (= n 1) "printed once in this book" (format "printed ~a times in this book" n)) mid (+ ny 92) (italic 15.5) INK 'centre)
  (rule dc (+ nx 20) (+ ny 102) (- (+ nx nw) 20) INK 0.8)
  ;; those met with oftenest come first, being the best evidence
  (define ps (sort (hash->list (hash-ref sort-pieces case-char (hash))) >
                   #:key (lambda (p) (+ (* 100 (length (cadddr p))) (caddr p)))))
  (define top (+ ny 104)) (define bottom (+ ny nh -10))
  (define end
    (clipped
     dc nx top nw (- bottom top)
     (lambda ()
       (define y0 (- (+ top 20) side-scroll))
       (if (null? ps)
           (for/fold ([yy y0]) ([l (wrap "No type of this sort is damaged enough to be known again." (italic 15) (- nw 40))])
             (txt dc l (+ nx 20) yy (italic 15) INK) (+ yy 18))
           (for/fold ([yy y0]) ([p (in-list ps)])
             (txt dc (first-up (damage-name (cadr p))) (+ nx 20) yy (roman 15.5) INK)
             (txt dc (car p) (- (+ nx nw) 20) yy (italic 14) FADED 'right)
             (define last-y
               (for/fold ([lx (+ nx 30)] [ly (+ yy 18)] #:result ly) ([q (in-list (reverse (cadddr p)))] [i (in-range 20)])
                 (define sg (leafpage-sig (car q)))
                 (define sw (txt-width sg (italic 15)))
                 (define over (> (+ lx sw) (- (+ nx nw) 18)))
                 (define ax (if over (+ nx 30) lx)) (define ay (if over (+ ly 18) ly))
                 (when (< (+ top 8) ay bottom)
                   (press-word dc sg ax ay (italic 15) RED #f (lambda () (go-to-page! (hash-ref page-of sg) (cadr q)))
                               #:help "Press to be taken to the place."))
                 (values (+ ax sw 10) ay)))
             (+ last-y 25))))))
  (set! side-limit (max 0.0 (- (+ end side-scroll) bottom)))
  (thumb dc (- (+ nx nw) 9) (+ top 4) bottom side-scroll side-limit (lambda (v) (set! side-scroll v)))
  (zone-under! nx ny nw nh))

;; --- the copies -------------------------------------------------------------------
(define (draw-copies dc x y w h)
  (define pw (min 860 (- w 60))) (define px (+ x (/ (- w pw) 2))) (define cx (+ px (/ pw 2)))
  (slip dc px (+ y 4) pw (- h 8) 33)
  (flower-band dc 1 "E" (+ px 40) (+ y 18) (- pw 80) 17 INK #:ends "FH")
  (txt dc "THE COPIES COMPARED" cx (+ y 66) (roman 25) INK 'centre)
  (define n (first-up (number-word (length (record-copies rec)))))
  (define intro
    (if (null? variants)
        (format "~a copies were made up, and they agree in every word. No forme was altered at press, or the altered sheets did not reach these copies. Proof more of the formes in Chapter VII, or make up more copies in Chapter VIII, and they may part company." n)
        (format "~a copies were made up. They differ in ~a ~a, where a forme was stopped and corrected while the sheets were being printed. The reading marked with a leaf is the one first set."
                n (number-word (length variants)) (if (= 1 (length variants)) "place" "places"))))
  (define lines (wrap intro (italic 16) (- pw 120)))
  (for ([l (in-list lines)] [i (in-naturals)]) (txt dc l cx (+ y 90 (* 19 i)) (italic 16) INK 'centre))
  (define top (+ y 90 (* 19 (length lines)) 2))
  (define bottom (+ y h -16))
  (rule dc (+ px 40) top (- (+ px pw) 40) INK 0.8)
  (define col2 (+ px 150)) (define cw (/ (- pw 190) 2))
  (define end
    (clipped
     dc px (+ top 1) pw (- bottom top)
     (lambda ()
       (define yv
         (for/fold ([yy (- (+ top 28) side-scroll)]) ([v (in-list variants)])
           (define-values (p ci l wd) (apply values v))
           (define i (hash-ref page-of (leafpage-sig p)))
           (define id (list 'variant i (tline-n l) ci (wd-x wd)))
           (define (go) (go-to-page! i wd))
           (when (and (over? (+ px 30) (- yy 18) (- pw 60) 40) (< top my bottom))
             (fill dc (rgb 158 36 22 0.09)) (send dc draw-rectangle (+ px 30) (- yy 19) (- pw 60) 41))
           (focus-mark dc id (+ px 44) yy)
           (txt dc (leafpage-sig p) (+ px 44) yy (roman 18) RED)
           (txt dc (format "line ~a" (tline-n l)) (+ px 44) (+ yy 16) (italic 14) FADED)
           (for ([r (in-list (wd-readings wd))] [k (in-range 2)])
             (define rx (+ col2 (* k cw)))
             (define rw (txt dc (shorten (reading-text r) (roman 20) (- cw 30)) rx yy (roman 20) INK))
             (when (reading-set? r) (leaf dc (+ rx rw 7) (- yy 10) 10 RED))
             (txt dc (shorten (string-append (if (= 1 (length (reading-copies r))) "Copy " "Copies ")
                                             (string-join (map copy-letter (reading-copies r)) ", "))
                              (italic 14.5) (- cw 16))
                  rx (+ yy 16) (italic 14.5) (if (member (the-copy) (reading-copies r)) RED FADED)))
           (when (< top yy bottom)
             (zone! (+ px 30) (- yy 18) (- pw 60) 40 #:id id #:click (lambda (a b) (go)) #:key (presses go)
                    #:help "Press to see the place in the book."))
           (rule dc (+ px 44) (+ yy 25) (- (+ px pw) 44) (rgb 38 26 18 0.25) 0.6)
           (+ yy 48)))
       ;; how each was made up
       (txt dc "HOW THEY WERE MADE UP" cx (+ yv 12) (roman 17) INK 'centre)
       (for*/fold ([yy (+ yv 38)]) ([s (in-list (record-copy-notes rec))]
                                    [l (in-list (wrap (string-append s ".") (italic 15.5) (- pw 100)))])
         (txt dc l (+ px 50) yy (italic 15.5) INK) (+ yy 18)))))
  (set! side-limit (max 0.0 (- (+ end side-scroll) bottom)))
  (thumb dc (- (+ px pw) 13) (+ top 6) bottom side-scroll side-limit (lambda (v) (set! side-scroll v)))
  (zone-under! px y pw h))

;; --- the account ------------------------------------------------------------------
;; The report was written for a screen of equal letters, and its tables stand by
;; counting spaces. Each run of words is set where its column falls, so the
;; tables hold in a face whose letters are of all widths.
(define account #f)
(define (the-account)
  (unless account
    (define (trim-blank ls)
      (define (d ls) (dropf ls (lambda (l) (string=? (string-trim l) ""))))
      (reverse (d (reverse (d ls)))))
    (define parts
      (let loop ([ls report] [cur '()] [out '()])
        (define (done) (let ([c (trim-blank (reverse cur))]) (if (null? c) out (cons c out))))
        (cond [(null? ls) (reverse (done))]
              [(regexp-match? #px"^\\s*═{20,}" (car ls)) (loop (cdr ls) '() (done))]
              [else (loop (cdr ls) (cons (car ls) cur) out)])))
    (set! account (if (null? parts) (list (list "THE ACCOUNT" "" "Nothing has been printed yet.")) parts)))
  (when (>= account-part (length account)) (set! account-part 0))
  account)
(define (part-title p)
  (define s (string-trim (car (regexp-split #px"\\s{2,}|:|\\(" (string-trim (car p))))))
  (if (string=? s (string-upcase s)) (first-up (string-downcase s)) s))

(define (draw-account dc x y w h)
  (define parts (the-account))
  (define pw (min 1000 (- w 40))) (define px (+ x (/ (- w pw) 2)))
  (slip dc px (+ y 4) pw (- h 8) 37)
  (define cx (+ px 22)) (define cw 190)
  (txt dc "The Contents" (+ cx (/ cw 2)) (+ y 40) (roman 19) RED 'centre)
  (flower-band dc 2 "PQ" (+ cx 30) (+ y 49) (- cw 60) 9 INK)
  (for/fold ([yy (+ y 80)] #:result (void)) ([p (in-list parts)] [i (in-naturals)])
    (define on? (= i account-part))
    (define f (if on? (roman 15) (italic 15)))
    (define ls (wrap (part-title p) f (- cw 6)))
    (define hh (* 17 (length ls)))
    (define hot? (over? cx (- yy 13) cw hh))
    (for ([l (in-list ls)] [k (in-naturals)])
      (txt dc l cx (+ yy (* 17 k)) f (cond [on? RED] [hot? INK] [else DIM])))
    (focus-mark dc (list 'part i) cx yy)
    (define (go) (set! account-part i) (set! side-scroll 0.0) (refresh))
    (zone! cx (- yy 13) cw hh #:id (list 'part i) #:click (lambda (a b) (go)) #:key (presses go))
    (+ yy hh 7))
  (define tx (+ cx cw 24)) (define tw (- (+ px pw) tx 26))
  (rule-v dc (- tx 12) (+ y 22) (+ y h -22) INK 0.8)
  (define part (list-ref parts account-part))
  (define top (+ y 16)) (define bottom (+ y h -16))
  (define u (min 8.0 (/ tw (max 74 (apply max 1 (map string-length part))))))
  (define fs (min 17.0 (* u 2.15)))
  (define end
    (clipped
     dc (- tx 6) top (+ tw 14) (- bottom top)
     (lambda ()
       (for/fold ([yy (- (+ top 26) side-scroll)]) ([l (in-list part)] [i (in-naturals)])
         (cond
           [(string=? (string-trim l) "") (+ yy 10)]
           [(regexp-match? #px"^\\s*[─—-]{12,}\\s*$" l) (rule dc tx (- yy 4) (+ tx tw) INK 0.8) (+ yy (* 1.22 fs))]
           [(= i 0) (spaced dc (shorten (string-trim l) (roman 19) (- tw 30)) tx yy (roman 19) RED 0.5) (+ yy 26)]
           [else
            (when (< (- top 20) yy (+ bottom 20)) (set-tabular dc l tx yy u fs))
            (+ yy (* 1.22 fs))])))))
  (set! side-limit (max 0.0 (- (+ end side-scroll) bottom)))
  (thumb dc (- (+ px pw) 13) top bottom side-scroll side-limit (lambda (v) (set! side-scroll v)))
  (zone-under! px y pw h))

;; Turned commas, which the report has only as straight ones.
(define (curl s0)
  (define s (regexp-replace* #px"(^|[\\s(\\[—])'(?=\\w)" s0 "\\1‘"))
  (if (regexp-match? #rx"\"" s)
      (regexp-replace* #rx"\"" (regexp-replace* #px"(^|[\\s(\\[—])\"" s "\\1“") "”")
      s))
(define (set-tabular dc l x y u fs)
  (define heading? (and (regexp-match? #px"^ {0,4}[A-Z]{3}" l) (string=? l (string-upcase l))))
  (define f (roman fs))
  (for/fold ([end -100] #:result (void)) ([m (in-list (regexp-match-positions* #px"\\S+(?: \\S+)*" l))])
    (define s (curl (substring l (car m) (cdr m))))
    ;; a figure standing in a column keeps its right edge, and words their left
    (define figure? (and (regexp-match? #px"^[-+0-9.,%×/]+$" s) (> (car m) 4)))
    (define at (max (if figure? (- (+ x (* u (cdr m))) (txt-width s f)) (+ x (* u (car m)))) (+ end 7)))
    (+ at (txt dc s at y f (if heading? RED INK)))))

;; ---------------------------------------------------------------------------
;; Documents, settings, sending out
;; ---------------------------------------------------------------------------
(define (use-source! p)
  (set! source-path p) (set! trouble #f) (set! copy-i 0) (set! opening 0) (set! forme-i 0)
  (pull!))
(define (open-document!)
  (define p (get-file "Choose the copy" frame #f #f #f '()
                      '(("Documents" "*.txt;*.md;*.markdown;*.xml;*.tei;*.tex;*.docx;*.html;*.htm;*.pdf")
                        ("Every file" "*.*"))))
  (when p (use-source! p)))

(define OWN-HINT
  (string-append
   "Write or paste here what is to be printed.\n\n"
   "Lines broken short are set as verse. A long paragraph is set as prose.\n"
   "Begin a speech with the speaker's name, as King. or Ham., and it is set as a play."))
(define (write-own!)
  (define d (new frame% [label "Your own copy"] [parent frame] [width 640] [height 620]))
  (define c (new editor-canvas% [parent d] [style '(no-hscroll)] [horizontal-inset 34] [vertical-inset 24]))
  (send c set-canvas-background PALE)
  (define t (new text%))
  (send t auto-wrap #t)
  (define delta (make-object style-delta% 'change-size 17))
  (send delta set-delta-face ROMAN 'roman)
  (send delta set-delta-foreground INK)
  (define base (send (send t get-style-list) find-named-style "Standard"))
  (when base (send base set-delta delta))
  (send t set-max-undo-history 200)
  (send t insert (if (file-exists? own-copy) (file->string own-copy) OWN-HINT))
  (send t set-position 0)
  (send c set-editor t)
  (define row (new horizontal-panel% [parent d] [stretchable-height #f] [alignment '(right center)] [border 8] [spacing 8]))
  (new button% [parent row] [label "Put it away"] [callback (lambda (b e) (send d show #f))])
  (new button% [parent row] [label "Send it to the case"] [style '(border)]
       [callback (lambda (b e)
                   (define s (send t get-text))
                   (cond
                     [(member (string-trim s) (list "" (string-trim OWN-HINT)))
                      (message-box "Your own copy" "There is nothing written yet." d '(ok))]
                     [else
                      (make-directory* home)
                      (call-with-output-file own-copy #:exists 'truncate (lambda (o) (write-string s o)))
                      (send d show #f) (use-source! own-copy)]))])
  (send d center)
  (send d show #t) (send c focus))

(define (save-settings! [to settings-file])
  (with-handlers ([exn:fail:filesystem? (lambda (e) (set! trouble "The settings could not be saved."))])
    (make-directory* home)
    (call-with-output-file to #:exists 'truncate
      (lambda (o) (write (list 'hand-press 1 (and source-path (path->string source-path)) live? (settings->datum)) o)))))
(define (load-settings! from)
  (define d (with-handlers ([exn:fail? (lambda (e) #f)])
              (parameterize ([read-accept-reader #f] [read-accept-lang #f] [read-accept-compiled #f])
                (call-with-input-file from read))))
  (cond
    [(and (list? d) (= 5 (length d)) (eq? (car d) 'hand-press))
     (when (and (string? (third d)) (file-exists? (third d))) (set! source-path (string->path (third d))))
     (set! live? (and (fourth d) #t))
     (datum->settings! (fifth d))
     #t]
    [else #f]))

(define (export!)
  (cond
    [(or job-running (not press-ready?) (not source-path))
     (set! trouble "Wait until the press is free, and then send the book out.") (refresh)]
    [else
     (define d (get-directory "Choose a folder to send the book to" frame))
     (when d (export-to! d))]))
(define (export-to! d)
  (set! exporting d) (set! trouble #f)
  (start-job! d
              (append (engine-arguments)
                      (list '("quiet?" . #t) '("tei?" . #t)
                            (cons "html?" (value-of 'out-html)) (cons "xslt?" (value-of 'out-xslt))
                            (cons "layout" (value-of 'out-layout)) (cons "copy-texts" (value-of 'out-copies))
                            (cons "witness" (the-copy))
                            (cons "modern-spelling?" (eq? (value-of 'letters) 'modern))
                            (cons "numbers?" (value-of 'numbers)))
                      (if (and (value-of 'out-html) (value-of 'out-fell))
                          (list (cons "face" "IM FELL English")
                                (cons "font-file" (path->string (simplify-path (path->complete-path fell-roman))))
                                (cons "fit" "0.975"))
                          '()))))
(define (finish-export!)
  (define d exporting)
  (set! exporting #f)
  (define stem (path->string (path-replace-extension (file-name source-path) #"")))
  (with-handlers ([exn:fail? (lambda (e) (set! trouble (plain-trouble (exn-message e))))])
    (when (or (value-of 'out-pdf) (and (value-of 'out-html) (value-of 'out-fell)))
      (copy-file type-note (build-path d "About the Fell types.txt") #t))
    (when (value-of 'out-pdf) (write-pdf! (build-path d (string-append stem ".leaves.pdf"))))
    (set! notice (format "Sent out to ~a" d))))

(define POINTS (/ 72 25.4))
(define (write-pdf! path)
  (define setup (new ps-setup%))
  (send setup set-scaling 1 1) (send setup set-translation 0 0)
  (send setup set-margin 0 0) (send setup set-editor-margin 0 0)
  (parameterize ([current-ps-setup setup])
    (define dc (new pdf-dc% [interactive #f] [use-paper-bbox #f] [as-eps #f]
                    [width (* POINTS (record-leaf-w rec))] [height (* POINTS (record-leaf-h rec))]
                    [output path]))
    (send dc start-doc "leaves")
    (for ([p (in-list (record-pages rec))])
      (send dc start-page)
      (send dc set-smoothing 'smoothed)
      (draw-type dc rec p (the-copy) (value-of 'letters) POINTS)
      (send dc end-page))
    (send dc end-doc)))

(define (save-leaf!)
  (when rec
    (define-values (l r) (opening-pages))
    (define i (or r l))
    (define p (put-file "Save the likeness" frame #f (string-append (leafpage-sig (page-at i)) ".png") "png" '()
                        '(("Pictures" "*.png"))))
    (when p (save-leaf-to! i p) (set! notice (format "Saved as ~a" p)) (refresh))))
(define (save-leaf-to! i p)
  (define ppm (/ 300 25.4))
  (define (ink i) (define-values (b W H) (render-ink rec (page-at i) (the-copy) (value-of 'letters) ppm)) (list b W H))
  (define a (ink i))
  (send (shade (first a) (second a) (third a) (and (back-of i) (first (ink (back-of i)))) (current-look) ppm i (folds) 1)
        save-file p 'png))

;; ---------------------------------------------------------------------------
;; The canvas and the frame
;; ---------------------------------------------------------------------------
(define (paint dc W H)
  (set! scale-now (if (method-in-interface? 'get-backing-scale (object-interface dc)) (send dc get-backing-scale) 1.0))
  (send dc set-smoothing 'smoothed)
  (send dc set-text-mode 'transparent)
  (set! zones '())
  (parameterize ([flower-scale scale-now])
    (draw-right dc W H)
    (draw-directions dc H))
  (set! seen-under (under mx my)))

;; What the hand is on: the page is drawn again only when this changes.
(define seen-under #f)
(define (under x y)
  (define z (zone-at x y))
  (list (and z (list (zone-x z) (zone-y z) (zone-w z) (zone-h z)))
        (and rec book-at (eq? view 'book) (> x LW)
             (let ([hit (word-under x y)]) (and hit (cadr hit))))))

(define (move-focus! d)
  ;; the directions come first, and the book's own controls after them
  (define all (filter zone-id (reverse zones)))
  (define-values (left right) (partition (lambda (z) (< (zone-x z) LW)) all))
  (define ids (remove-duplicates (map zone-id (append left right))))
  (unless (null? ids)
    (define i (index-of ids focus))
    (set! focus (list-ref ids (modulo (if i (+ i d) (if (> d 0) 0 -1)) (length ids))))
    (set! kb-focus? #t)
    (define z (zone-of focus))
    (set! help-now (and z (zone-help z)))
    (refresh)))
(define (zone-of id) (findf (lambda (z) (equal? (zone-id z) id)) zones))

(define (mouse-down! x y)
  (define z (zone-at x y))
  (set! kb-focus? #f) (set! flash #f) (set! notice #f)
  (unless (and z editing (equal? (zone-id z) editing)) (stop-editing!))
  (when z
    (when (zone-id z) (set! focus (zone-id z)))
    (when (zone-drag z)
      (set! drag-zone z) (set! drag-from (list x y pan-x pan-y))
      (when (zone-id z) ((zone-drag z) x y)))
    (when (zone-click z) ((zone-click z) x y)))
  (refresh))
(define (mouse-move! x y held?)
  (define z (zone-at x y))
  (cond
    [(and drag-zone held?) ((zone-drag drag-zone) x y)]
    [else (set! drag-zone #f) (set! drag-from #f)
          (set! help-now (and z (zone-help z)))
          (unless (equal? (under x y) seen-under) (refresh))])
  z)
(define (wheel! d ctl?)
  (define (more at limit by) (max 0.0 (min limit (+ at (* d by)))))
  (cond
    [(< mx LW) (set! scroll (more scroll scroll-limit 46.0))]
    [(and (eq? view 'book) ctl?) (zoom-by! (if (< d 0) 1.2 (/ 1 1.2)) mx my)]
    [(and (eq? view 'book) (> zoom 1.0)) (set! pan-y (- pan-y (* d 60.0)))]
    [(memq view '(book sheet)) (turn! d)]
    [else (set! side-scroll (more side-scroll side-limit 54.0))])
  (refresh))
(define (key-down! e)
  (define k (send e get-key-code))
  (define z (and kb-focus? focus (zone-of focus)))
  (cond
    [editing (edit-key e)]
    [(eqv? k #\tab) (move-focus! (if (send e get-shift-down) -1 1))]
    [(and z (zone-key z) ((zone-key z) k)) (refresh)]
    [else
     (case k
       [(left prior) (turn! -1)] [(right next) (turn! 1)]
       [(up) (set! side-scroll (max 0.0 (- side-scroll 40)))]
       [(down) (set! side-scroll (min side-limit (+ side-scroll 40)))]
       [(home) (when (eq? view 'book) (set! opening 0))]
       [(end) (when (and rec (eq? view 'book)) (set! opening (last-opening)))]
       [(escape) (set! kb-focus? #f) (set! flash #f)]
       [(#\+ #\=) (when (eq? view 'book) (zoom-by! 1.25 #f #f))]
       [(#\-) (when (eq? view 'book) (zoom-by! 0.8 #f #f))]
       [else (void)])
     (refresh)]))

(define press-canvas%
  (class canvas%
    (inherit get-dc get-client-size set-cursor)
    (super-new [style '(no-autoclear)])
    (define cursors (hash 'hand (make-object cursor% 'hand) 'arrow (make-object cursor% 'arrow)
                          'ibeam (make-object cursor% 'ibeam)))
    (define/override (on-paint)
      (define-values (W H) (get-client-size))
      (paint (get-dc) W H))
    (define/override (on-size w h) (refresh))
    (define/override (on-event e)
      (define x (send e get-x)) (define y (send e get-y))
      (set! mx x) (set! my y)
      (case (send e get-event-type)
        [(left-down) (send this focus) (mouse-down! x y)]
        [(left-up) (set! drag-zone #f) (set! drag-from #f) (refresh)]
        [(motion) (define z (mouse-move! x y (send e get-left-down)))
                  (set-cursor (hash-ref cursors (if z (zone-cursor z) 'arrow)))]
        [(leave) (set! mx -1) (set! my -1) (set! help-now #f) (refresh)]))
    (define/override (on-char e)
      (case (send e get-key-code)
        [(wheel-up) (wheel! -1 (send e get-control-down))]
        [(wheel-down) (wheel! 1 (send e get-control-down))]
        [(release) (void)]
        [else (key-down! e)]))))

(define press-frame%
  (class frame%
    (super-new)
    (define/augment (on-close)
      (stop-editing!) (save-settings!)
      (when press (place-kill press) (set! press #f))
      (when anim-timer (send anim-timer stop))
      (send live-timer stop) (send look-timer stop))
    ;; Tab and the arrows belong to the page and not to the window
    (define/override (on-subwindow-char r e)
      (cond [(and (eq? r canvas) (memv (send e get-key-code) '(#\tab left right up down escape #\return)))
             (send canvas on-char e) #t]
            [else (super on-subwindow-char r e)]))))

(define (menus f)
  (define bar (new menu-bar% [parent f]))
  (define (menu name) (new menu% [label name] [parent bar]))
  (define (item m label act [key #f])
    (new menu-item% [label label] [parent m] [shortcut key]
         [callback (lambda (i e) (stop-editing!) (act) (refresh))]))
  (define OWN '(("Hand-Press settings" "*.handpress") ("Every file" "*.*")))
  (define a (menu "&Copy"))
  (item a "&Open a document…" open-document! #\o)
  (item a "&Write it yourself…" write-own! #\n)
  (new separator-menu-item% [parent a])
  (item a "&Keep these settings as…"
        (lambda () (define p (put-file "Keep the settings" f #f "settings.handpress" "handpress" '() OWN))
          (when p (save-settings! p))) #\s)
  (item a "&Take up settings…"
        (lambda () (define p (get-file "Take up settings" f #f #f #f '() OWN))
          (when p (if (load-settings! p) (pull!) (set! trouble "That file does not hold Hand-Press settings.")))))
  (item a "&Put everything back as the house keeps it" reset-all!)
  (new separator-menu-item% [parent a])
  (item a "&Send the book out…" export! #\e)
  (item a "Take a &likeness of this leaf…" save-leaf! #\l)
  (new separator-menu-item% [parent a])
  (item a "Leave" (lambda () (when (send f can-close?) (send f on-close) (send f show #f))) #\q)
  (define p (menu "&Press"))
  (item p "&Pull the bar" pull! #\p)
  (item p "Leave &off" leave-off!)
  (item p "Cast another &seed" (lambda () (set-value! 'seed (add1 (random 9999))) (unless live? (pull!))) #\r)
  (define v (menu "&View"))
  (for ([x (in-list VIEWS)] [k '(#\1 #\2 #\3 #\4 #\5)])
    (item v (cdr x) (lambda () (look-at! (car x))) k))
  (new separator-menu-item% [parent v])
  (item v "&Mark the departures from copy" (lambda () (set-value! 'marks (not (value-of 'marks)))) #\m)
  (item v "&Ring the damaged letters" (lambda () (set-value! 'damage-marks (not (value-of 'damage-marks)))) #\d)
  (define h (menu "&Help"))
  (item h "&About the Hand-Press"
        (lambda ()
          (message-box "The Hand-Press"
                       (string-append
                        "A simulation of hand-press composition, and of the New Bibliography run back over the result.\n\n"
                        "The page is drawn from the TEI record of the run and from nothing else. The positions, spellings, accidents and damage are the simulation's; the look of the ink and paper is only a likeness.\n\n"
                        "The Fell Types are digitally reproduced by Igino Marini.\nwww.iginomarini.com")
                       f '(ok no-icon)))))

(define anim-timer #f)
(define (prepare!)
  (unless (and (file-exists? settings-file) (load-settings! settings-file))
    (set-value! 'book-title "The Tragicall Historie of Hamlet, Prince of Denmarke")
    (set-value! 'author "William Shakespeare"))
  (send live-timer stop)
  (unless source-path (set! source-path (simplify-path (path->complete-path hamlet))))
  (set! wanted? #t)
  (warm-press!))
(define (open-window)
  (prepare!)
  (define-values (sw sh) (get-display-size))
  (set! frame (new press-frame% [label "The Hand-Press"]
                   [width (min 1500 (- (or sw 1400) 30))] [height (min 980 (- (or sh 860) 10))]))
  (send frame min-width 1060) (send frame min-height 640)
  (menus frame)
  (set! canvas (new press-canvas% [parent frame]))
  (set! anim-timer
        (new timer% [interval 60]
             [notify-callback
              (lambda ()
                (when (if rec
                          (and job-running (> (- (current-inexact-milliseconds) job-started) 900))
                          (or job-running (not press-ready?)))
                  (refresh)))]))
  (send frame center)
  (send frame show #t)
  (send canvas focus)
  frame)

;; For the checks, which look at the page without opening a window.
(define (wait-for-press! [limit 120])
  (define t (current-inexact-milliseconds))
  (let loop ()
    (when (or job-running wanted? (not press-ready?))
      (when (> (- (current-inexact-milliseconds) t) (* 1000 limit)) (error "the press did not answer"))
      (sleep/yield 0.05) (loop))))
(define (paint-to! path W H [k 1.0])
  (define bm (make-bitmap W H #:backing-scale k))
  (define dc (new bitmap-dc% [bitmap bm]))
  (paint dc W H)
  (let loop ()
    (when (and (pair? waiting) rec)
      (define k (car waiting)) (set! waiting (cdr waiting)) (make-leaf! k) (loop)))
  (paint dc W H)
  (when path (void (send bm save-file path 'png))))
(define (state! #:view [v #f] #:chapter [c #f] #:opening [o #f] #:scroll [s #f] #:forme [f #f]
                #:metal [m 'same] #:part [p #f] #:copy [cp #f] #:zoom [z #f] #:char [ch #f] #:live [lv 'same])
  (when v (look-at! v)) (when c (set! chap c) (set! scroll 0.0)) (when o (set! opening o))
  (when s (set! scroll s)) (when f (set! forme-i f)) (unless (eq? m 'same) (set! metal? m))
  (when p (set! account-part p)) (when cp (set! copy-i cp)) (when z (set! zoom z))
  (when ch (set! case-char ch)) (unless (eq? lv 'same) (set! live? lv)))
(define (move! x y) (set! mx x) (set! my y) (mouse-move! x y #f))
(define (click! x y) (move! x y) (mouse-down! x y) (set! drag-zone #f) (set! drag-from #f))
(define (click-on! id) (define z (zone-of id)) (unless z (error 'click-on! "nothing there: ~a" id))
  (click! (+ (zone-x z) (/ (zone-w z) 2)) (+ (zone-y z) (/ (zone-h z) 2))))
(define (key-on! id k) (define z (zone-of id)) (and z (zone-key z) ((zone-key z) k)))
(define (press-key! k) (key-down! (new key-event% [key-code k])))
(define (the-record) rec) (define (the-trouble) trouble) (define (the-zones) zones)
(define (the-view) view) (define (the-editing) editing) (define (the-text) edit-text)
(define (start!) (prepare!))
(define (stop!) (when press (place-kill press) (set! press #f)))
(define export-to!* export-to!) (define save-leaf-to!* save-leaf-to!)
(define forme-plan* forme-plan) (define PLANS* PLANS) (define pull!* pull!) (define use-source!* use-source!)
(define the-notice (lambda () notice)) (define (home-dir) home)
(define zone-id* zone-id) (define (zone-box z) (list (zone-x z) (zone-y z) (zone-w z) (zone-h z)))
(module+ checks
  (provide wait-for-press! paint-to! state! move! click! click-on! key-on! press-key! the-record the-trouble the-zones the-view the-editing the-text start! stop! export-to!* save-leaf-to!* forme-plan* PLANS* pull!* use-source!* the-notice home-dir zone-id* zone-box))
