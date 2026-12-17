#lang racket/base
;;; Checks on the window, made without opening it: the page is drawn on a
;;; bitmap, and pressed and written on there.   raco test app/check.rkt

(module+ test
  (require "check-home.rkt" rackunit racket/file racket/list racket/string racket/runtime-path
           (submod "window.rkt" checks) "options.rkt" "record.rkt" "plate.rkt")
  (define-runtime-path areopagitica "../samples/areopagitica.txt")
  (check-equal? (home-dir) tmp "the checks keep to their own folder")
  (define (draw [w 1500] [h 800]) (paint-to! #f w h 1.0))
  (define (print!) (pull!*) (wait-for-press!) (check-false (the-trouble)) (draw))

  (void (start!))
  (check-false (the-record)) (draw)                ; the page before any book
  (wait-for-press!) (draw)
  (check-false (the-trouble))
  (check-equal? (length (record-pages (the-record))) 12 "Hamlet's scene is printed")

  ;; --- every control of every chapter can be reached, and alters its setting
  (state! #:live #f)
  (define (reach id)                               ; scrolls as a reader would
    (let loop ([s 0.0])
      (state! #:scroll s) (draw)
      (cond [(findf (lambda (z) (equal? (zone-id* z) id)) (the-zones)) #t]
            [(< s 900.0) (loop (+ s 120.0))]
            [else #f])))
  (for ([o (in-list OPTIONS)])
    (define id (opt-id o))
    (reset-all!)
    (state! #:chapter (opt-chapter o))
    (define before (value-of id))
    (case (opt-kind o)
      [(tick) (check-true (reach id) (format "~a is on the page" id))
              (click-on! id)]
      [(choose) (check-true (reach id) (format "~a is on the page" id)) (key-on! id 'right)]
      [(slide) (check-true (reach id) (format "~a is on the page" id))
               (key-on! id (if (and before (>= before (opt-hi o))) 'left 'right))]
      [(words) (check-true (reach id) (format "~a is on the page" id))
               (click-on! id) (check-equal? (the-editing) id)
               (for ([c "12 a"]) (press-key! c)) (press-key! #\return)
               (check-equal? (value-of id) "12 a")]
      [(men) (check-true (reach (list id "C"))) (click-on! (list id "C"))])
    (check-not-equal? (value-of id) before (format "~a answers to the hand" id)))

  ;; --- a figure can be written in, and nonsense cannot
  (reset-all!) (state! #:chapter 4) (reach '(seed write))
  (click-on! '(seed write)) (for ([c "77"]) (press-key! c)) (press-key! #\return)
  (check-equal? (value-of 'seed) 77)
  (draw) (click-on! '(seed write)) (for ([c "fish"]) (press-key! c)) (press-key! #\return)
  (check-equal? (value-of 'seed) 77 "a word is not a seed")
  (draw) (click-on! '(seed write)) (for ([c "999999"]) (press-key! c)) (press-key! 'escape)
  (check-equal? (value-of 'seed) 77 "Escape leaves it as it was")

  ;; --- the engine takes the far end of every control
  (for ([o (in-list OPTIONS)] #:when (opt-kw o))
    (for ([v (in-list (case (opt-kind o)
                        [(tick) (list (not (opt-default o)))]
                        [(choose) (map car (opt-choices o))]
                        [(slide) (list (opt-lo o) (opt-hi o))]
                        [(men) (list (map car (opt-choices o)) '("E"))]
                        [(words) (if (eq? (opt-id o) 'concurrent) '("4, 2" "fish") '("A <b> & \"c\" — é" ""))]))])
      (reset-all!) (set-value! (opt-id o) v)
      (pull!*) (wait-for-press!)
      (check-false (the-trouble) (format "~a at ~s: ~a" (opt-id o) v (the-trouble)))))
  (reset-all!)

  ;; --- every view, in every format
  (for ([f (in-list '("folio" "folio6" "octavo" "quarto"))])
    (set-value! 'format f) (print!)
    (for* ([v '(book sheet case copies account)] [size '((1500 800) (1060 600))])
      (state! #:view v) (draw (car size) (cadr size))
      (for ([i 40]) (press-key! 'right)) (draw) (for ([i 40]) (press-key! 'left))))

  ;; --- the sheet: what is printed on one side must back what is on the other
  (for* ([(folds plans) (in-hash PLANS*)])
    (define outer (first plans)) (define inner (second plans)) (define half (third plans))
    (define (leaf n) (quotient (add1 n) 2))
    (for ([a outer] [b inner])
      (check-equal? (map leaf a) (map leaf (reverse b)) "turned over side to side, each leaf backs itself"))
    (if (= folds 2)
        ;; turned end over end, the upper row comes behind the lower
        (check-equal? (map leaf (second half)) (map leaf (first half)))
        (for ([row half]) (check-equal? (map leaf row) (map leaf (reverse row))))))

  ;; --- a longer book, with copies that differ
  (set-value! 'format "folio6") (set-value! 'proof-rate 1.0) (set-value! 'copies 6)
  (use-source!* areopagitica) (wait-for-press!) (check-false (the-trouble))
  (state! #:view 'copies) (draw)
  (define r (the-record))
  (define split (filter (lambda (x) (> (length (wd-readings (cadddr x))) 1)) (record-words r)))
  (check-true (pair? split) "copies differ when every forme is proofed")
  (for ([x split])
    (define w (cadddr x))
    (define seen (for/list ([c (record-copies r)]) (let-values ([(s m?) (word-in-copy w c 'set)]) s)))
    (check-true (> (length (remove-duplicates seen)) 1) "and the window shews each copy its own reading"))
  (define line (findf (lambda (z) (and (pair? (zone-id* z)) (eq? (car (zone-id* z)) 'variant))) (the-zones)))
  (click-on! (zone-id* line))
  (check-equal? (the-view) 'book "pressing a variant opens the book at the place")
  (draw)
  ;; words fall inside the leaf
  (for ([x (in-list (record-words r))])
    (define g (page-geometry r (car x)))
    (define w (cadddr x))
    (check-true (<= -0.01 (wd-x w) (+ (wd-x w) (wd-w w)) (+ 0.6 (record-measure r)))
                (format "~a stands within the measure" (wd-glyph w))))

  ;; --- sending out
  (define out (build-path tmp "out")) (make-directory* out)
  (set-value! 'out-copies 3)
  (export-to!* out) (wait-for-press!) (check-false (the-trouble))
  (define names (map path->string (directory-list out)))
  (for ([n '("areopagitica.tei.xml" "areopagitica.html" "areopagitica.report.txt" "areopagitica.leaves.pdf"
             "facsimile.css" "IMFeENrm28P.otf" "About the Fell types.txt" "areopagitica.copy-c.txt")])
    (check-not-false (member n names) (format "~a is sent out" n)))
  (check-false (member "areopagitica.copy-d.txt" names) "and no more copies than were asked for")
  (check-equal? (subbytes (file->bytes (build-path out "areopagitica.leaves.pdf")) 0 5) #"%PDF-")
  (check-true (string-contains? (the-notice) "Sent out"))
  (save-leaf-to!* 0 (build-path out "leaf.png"))
  (check-true (> (file-size (build-path out "leaf.png")) 100000))

  ;; --- things that go wrong are said
  (use-source!* (build-path tmp "nothing here.txt"))
  (check-true (string-contains? (the-trouble) "cannot be found")) (draw)
  (call-with-output-file (build-path tmp "empty.txt") void)
  (use-source!* (build-path tmp "empty.txt")) (draw)
  (check-true (string-contains? (the-trouble) "nothing written"))
  (stop!)
  (delete-directory/files tmp))
