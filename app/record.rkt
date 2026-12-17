#lang racket/base
;;; The printed book, read back from its own record.
;;;
;;; The app draws what the .tei.xml says and nothing else, on the same rule as
;;; tei-html.rkt: if a thing is missing from the file it is missing from the
;;; page. Nothing here is computed from the book in memory, so this cannot come
;;; to disagree with the facsimile about what was printed. It is a second way of
;;; looking at the record and not a second opinion about it.
;;;
;;; Everything is a prefab structure because the reading is done in the place
;;; where the press runs, and the result is handed across to the window.

(require xml racket/list racket/string racket/port)

(provide read-record
         (struct-out wd) (struct-out reading) (struct-out tline)
         (struct-out leafpage) (struct-out ruleinfo) (struct-out record)
         word-in-copy word-sorts sort-ref-index sort-ref-id sort-ref-damage
         sort-ref-severity record-words)

;; x, w      ems from the edge of the column, as the compositor's spaces left it
;; glyph     the sorts as set; plain, the same letters without the conventions
;; modern    the regularised form, where the file gives one
;; sorts     ((index id damage severity) ...)
;; readings  () or the readings the copies divide between
(struct wd (x w glyph plain modern cause note italic? sorts composed readings) #:prefab)
(struct reading (copies text set?) #:prefab)
(struct tline (n kind words) #:prefab)
(struct ruleinfo (place id worked damage) #:prefab)
(struct leafpage (sig compositor forme leaf sheet role series pressure
                      columns head head-damage number number-note
                      signature catchword rules leaf-note)
  #:prefab)
(struct record (pages copies copy-notes
                      leaf-h leaf-w type-h type-w inner head outer tail gutter
                      columns lines measure title collation paper damage-names)
  #:prefab)

(define sort-ref-index car)
(define sort-ref-id cadr)
(define sort-ref-damage caddr)
(define sort-ref-severity cadddr)

;; --- small tools over xml ---------------------------------------------------
(define (tag e) (element-name e))
(define (attr e k [d #f])
  (define a (for/first ([a (in-list (element-attributes e))]
                        #:when (eq? (attribute-name a) k)) a))
  (if a (attribute-value a) d))
(define (num e k [d 0.0]) (or (string->number (or (attr e k #f) "")) d))
(define (kids e [name #f])
  (for/list ([c (in-list (element-content e))]
             #:when (and (element? c) (or (not name) (eq? (tag c) name)))) c))
(define (kid e name) (let ([k (kids e name)]) (and (pair? k) (car k))))
(define (text-of e)
  (cond [(pcdata? e) (pcdata-string e)]
        [(cdata? e) (cdata-string e)]
        [(entity? e)
         (case (entity-text e)
           [(amp) "&"] [(lt) "<"] [(gt) ">"] [(quot) "\""] [(apos) "'"]
           [else (if (exact-integer? (entity-text e)) (string (integer->char (entity-text e))) "")])]
        [(element? e) (apply string-append (map text-of (element-content e)))]
        [else ""]))
(define (find-all e name)
  (let loop ([e e] [out '()])
    (define out* (if (eq? (tag e) name) (cons e out) out))
    (for/fold ([o out*]) ([c (in-list (element-content e))] #:when (element? c))
      (loop c o))))
(define (all e name) (reverse (find-all e name)))
(define (one e name) (let ([a (all e name)]) (and (pair? a) (car a))))

;; --- a word -----------------------------------------------------------------
(define (parse-sorts s)
  (for/list ([spec (in-list (string-split s ";"))]
             #:when (<= 3 (length (string-split spec ":"))))
    (define p (string-split spec ":"))
    (list (or (string->number (first p)) 0) (second p) (third p)
          (if (> (length p) 3) (or (string->number (fourth p)) 0.5) 0.5))))

(define (read-word w)
  (define ch (kid w 'choice))
  (define app (kid w 'app))
  (define readings
    (if app
        (for/list ([r (in-list (kids app 'rdg))])
          (reading (for/list ([x (in-list (string-split (attr r 'wit "")))])
                     (string-trim x "#" #:right? #f))
                   (text-of r) (and (attr r '|hp:set|) #t)))
        '()))
  (define parts (if ch (kids ch) '()))
  (define plain
    (cond [(pair? parts) (text-of (car parts))]
          [app (let ([s (or (findf reading-set? readings)
                            (and (pair? readings) (car readings)))])
                 (if s (reading-text s) ""))]
          [else (text-of w)]))
  (define modern (if (> (length parts) 1) (text-of (cadr parts)) plain))
  (define ana (attr w 'ana "#copy"))
  (wd (num w '|hp:x|) (num w '|hp:w|)
      (attr w '|hp:glyph| plain) plain modern
      (string-trim ana "#" #:right? #f)
      (attr w '|hp:note| "")
      (equal? (attr w 'rend) "italic")
      (parse-sorts (attr w '|hp:sorts| ""))
      (attr w '|hp:composed| #f)
      readings))

;; What this copy has at this word, and whether the type described in the
;; record is the type that printed it. Where the copy has the other reading the
;; pieces are indexed against letters that are not there, so they are dropped.
(define (word-in-copy w copy mode)
  (define mine
    (for/first ([r (in-list (wd-readings w))] #:when (member copy (reading-copies r))) r))
  (cond
    [(and mine (not (reading-set? mine))) (values (reading-text mine) #f)]
    [else (values (case mode
                    [(set) (wd-glyph w)]
                    [(plain) (wd-plain w)]
                    [else (wd-modern w)])
                  (eq? mode 'set))]))
(define (word-sorts w copy)
  (define-values (t mine?) (word-in-copy w copy 'set))
  (if mine? (wd-sorts w) '()))

;; --- a page -----------------------------------------------------------------
(define (read-column col)
  (let loop ([cs (element-content (or (one col 'ab) col))] [cur #f] [ws '()] [out '()])
    (define (flush) (if cur (cons (tline (car cur) (cadr cur) (reverse ws)) out) out))
    (cond
      [(null? cs) (reverse (flush))]
      [(not (element? (car cs))) (loop (cdr cs) cur ws out)]
      [(eq? (tag (car cs)) 'lb)
       (define l (car cs))
       (loop (cdr cs) (list (or (string->number (attr l 'n "0")) 0) (attr l '|hp:kind| ""))
             '() (flush))]
      [(eq? (tag (car cs)) 'w) (loop (cdr cs) cur (cons (read-word (car cs)) ws) out)]
      [else (loop (cdr cs) cur ws out)])))

(define (read-page p notes)
  (define (fw type)
    (for/first ([f (in-list (kids p 'fw))] #:when (equal? (attr f 'type) type)) f))
  (define head (fw "head"))
  (define no (fw "pageNum"))
  (define sig (attr p 'n ""))
  (define leaf (attr p '|hp:leaf| ""))
  (leafpage sig (string-replace (attr p 'resp "") "#comp" "")
            (attr p '|hp:forme| "") leaf (attr p '|hp:sheet| "")
            (attr p '|hp:role| "text") (attr p '|hp:series| "main")
            (num p '|hp:pressure|)
            (for/list ([c (in-list (kids p 'div))]) (read-column c))
            (if head (text-of head) "") (if head (attr head '|hp:damage| "") "")
            (if no (text-of no) "") (if no (attr no '|hp:note| "") "")
            (let ([f (fw "sig")]) (if f (text-of f) ""))
            (let ([f (fw "catch")]) (if f (text-of f) ""))
            (for/list ([m (in-list (kids p 'milestone))]
                       #:when (equal? (attr m 'unit) "rule"))
              (ruleinfo (attr m 'type "") (attr m '|hp:id| "") (attr m '|hp:worked| "")
                        (attr m '|hp:damage| "")))
            (hash-ref notes leaf "")))

(define (read-record path)
  (define doc
    (parameterize ([collapse-whitespace #f] [xexpr-drop-empty-attributes #f])
      (document-element (call-with-input-file path read-xml))))
  (define hdr (kid doc 'teiHeader))
  (define layout (one hdr 'layout))
  (define (dims type)
    (for/first ([d (in-list (all hdr 'dimensions))] #:when (equal? (attr d 'type) type)) d))
  (define (mm d k) (or (and d (string->number (text-of (one d k)))) 0))
  (define leaf (dims "leaf"))
  (define written (dims "written"))
  (define bibl (one hdr 'bibl))
  (define measure-note (let ([n (kid bibl 'note)]) (if n (text-of n) "")))
  (define (from rx s d)
    (define m (regexp-match rx s))
    (if m (string->number (cadr m)) d))
  (define notes
    (for/hash ([c (in-list (append (all hdr '|hp:cancel|) (all hdr '|hp:excision|)))])
      (cond
        [(attr c 'at)
         (values (string-trim (attr c 'at) #px"[rv]$")
                 (format "A cancel: this leaf was cut out and another pasted in its place. ~a"
                         (text-of c)))]
        [else
         (values (format "~a~a" (attr c 'bound-as "?") (attr c 'leaf "1"))
                 (format "Printed as leaf ~a of gathering ~a, and cut out to be bound here."
                         (attr c 'leaf "?") (attr c 'from "?")))])))
  (define pages
    (for/list ([d (in-list (all (kid doc 'text) 'div))]
               #:when (equal? (attr d 'type) "page"))
      (read-page d notes)))
  (define wits (all hdr 'witness))
  (record pages
          (for/list ([w (in-list wits)]) (attr w '|xml:id| ""))
          (for/list ([w (in-list wits)]) (text-of w))
          (mm leaf 'height) (mm leaf 'width) (mm written 'height) (mm written 'width)
          (num layout '|hp:inner|) (num layout '|hp:head|)
          (num layout '|hp:outer|) (num layout '|hp:tail|) (num layout '|hp:gutter| 2.2)
          (from #px"([0-9]+) column" measure-note 1)
          (from #px"([0-9]+) lines" measure-note 38)
          (exact->inexact (from #px"^([0-9.]+?)\\.? ems" measure-note 21))
          (let ([t (one hdr 'title)]) (if t (text-of t) ""))
          (let ([e (kid bibl 'extent)]) (if e (text-of e) ""))
          (let ([s (one hdr 'support)]) (if s (text-of s) ""))
          (for*/hash ([t (in-list (all hdr 'taxonomy))]
                      #:when (equal? (attr t '|xml:id|) "hp.damage")
                      [c (in-list (kids t 'category))])
            (values (attr c '|xml:id| "") (text-of c)))))

(define (record-words r)
  (for*/list ([p (in-list (record-pages r))] [(c ci) (in-indexed (leafpage-columns p))]
              [l (in-list c)] [w (in-list (tline-words l))])
    (list p ci l w)))
