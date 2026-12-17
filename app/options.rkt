#lang racket/base
;;; Everything the app can set, in one table.
;;;
;;; A row is one control: which argument of `run-handpress' it feeds, which
;;; command-line flag it answers to, the chapter it is printed in, and what it
;;; does in plain words. The window draws itself from this table and the run is
;;; called from it, so a control cannot exist in one and not the other. The test
;;; at the foot reads main.rkt and fails if a flag is added there and not here.

(require racket/list racket/string racket/file racket/runtime-path
         (for-syntax racket/base
                     (only-in "../book.rkt" MIS-RESUME-RATE)
                     (only-in "../compositor.rkt" MIS-POINT-RATE MIS-SPACE-RATE
                              MIS-TRANSPOSE-RATE MIS-DROP-RATE)
                     (only-in "../press.rkt" PROOF-RATE IMPRESSION-FAULT-RATE)
                     (only-in "../binding.rkt" BINDING-ERROR-RATE)
                     (only-in "../recurrence.rkt" DEFAULT-DISCRIMINATION)
                     (only-in "../titlepage.rkt" PRINTERS PUBLISHERS)))

;; The engine's own figures, taken when this file is compiled. They are still
;; settled in the engine and nowhere else, and a change there recompiles this;
;; but the window need not load the engine, with its ten megabytes of period
;; spellings, only to know where a slider starts.
(define-syntax (take-from-engine stx)
  (define values
    (hash 'MIS-RESUME-RATE MIS-RESUME-RATE
          'MIS-POINT-RATE MIS-POINT-RATE
          'MIS-SPACE-RATE MIS-SPACE-RATE
          'MIS-TRANSPOSE-RATE MIS-TRANSPOSE-RATE
          'MIS-DROP-RATE MIS-DROP-RATE
          'PROOF-RATE PROOF-RATE
          'IMPRESSION-FAULT-RATE IMPRESSION-FAULT-RATE
          'BINDING-ERROR-RATE BINDING-ERROR-RATE
          'DEFAULT-DISCRIMINATION DEFAULT-DISCRIMINATION
          'PRINTERS PRINTERS
          'PUBLISHERS PUBLISHERS))
  (syntax-case stx ()
    [(_ id ...)
     (with-syntax ([(v ...) (for/list ([i (in-list (syntax->list #'(id ...)))])
                              (datum->syntax stx (hash-ref values (syntax-e i))))])
       #'(begin (define id 'v) ...))]))
(take-from-engine MIS-RESUME-RATE MIS-POINT-RATE MIS-SPACE-RATE MIS-TRANSPOSE-RATE MIS-DROP-RATE
                  PROOF-RATE IMPRESSION-FAULT-RATE BINDING-ERROR-RATE DEFAULT-DISCRIMINATION PRINTERS PUBLISHERS)

(provide (struct-out opt) (struct-out chapter) CHAPTERS OPTIONS
         opt-of value-of set-value! reset-chapter! reset-all! opt-changed?
         engine-arguments settings->datum datum->settings! value->text
         options-in on-option-change)

;; kind: slide | choose | tick | words | men | number
;; none: for a slider whose lowest stop means "leave it to the house" (#f)
(struct opt (id kw flag chapter kind label help default lo hi step choices none shown)
  #:transparent)
(struct chapter (n title blurb) #:transparent)

(define CHAPTERS
  (list
   (chapter 1 "Of the Copy"
            "Every book begins as somebody's papers. Choose what is to be printed, what state it reached the house in, and how closely it was measured out beforehand.")
   (chapter 2 "Of the Sheet"
            "Paper is bought by the ream and folded to make the book. The size of the sheet and the number of folds settle the size of the leaf; nothing else does.")
   (chapter 3 "Of the Case"
            "The type lies in boxes, and there is only so much of it. When a box is empty the workman must make shift, and the shift is printed.")
   (chapter 4 "Of the Workmen"
            "Compositors are known by their spelling. These are the men whom Hinman and Blayney distinguished, with the habits they gave them.")
   (chapter 5 "Of Errours"
            "No source gives a rate for most of these. They are set low and may be raised, to see what each kind of fault looks like upon the page.")
   (chapter 6 "Of the Press"
            "Two men work off one forme at a time. How many sheets are wanted, and what other work is in the house, decide how long the type is kept from the case.")
   (chapter 7 "Of Correction"
            "A proof is read while the press goes on working, so sheets of both states go into the heap, and no two copies need agree.")
   (chapter 8 "Of the Warehouse"
            "The sheets are dried, gathered, folded and sewn. Here the copies are made up, and here they may be made up wrongly.")
   (chapter 9 "Of the Title-page"
            "The title-page is set last and read first. Leave a line empty, and it is taken from the document or supplied by the house.")
   (chapter 10 "Of Shewing"
            "These change only how the printed sheet is shewn to you: the ink, the paper and the marks laid over them. They alter nothing in the book, and need no new printing.")
   (chapter 11 "Of Sending Out"
            "What is written to the folder you choose when the book is sent out. It is printed again from the same settings and the same seed, so it is the same book.")))

(define (slide id kw flag ch label default lo hi step help #:none [none #f] #:shown [shown #f])
  (opt id kw flag ch 'slide label help default lo hi step #f none shown))
(define (choose id kw flag ch label default choices help)
  (opt id kw flag ch 'choose label help default #f #f #f choices #f #f))
(define (tick id kw flag ch label default help)
  (opt id kw flag ch 'tick label help default #f #f #f #f #f #f))
(define (words id kw flag ch label default help #:choices [choices #f] #:none [none #f])
  (opt id kw flag ch 'words label help default #f #f #f choices none #f))

(define (pct n) (lambda (v) (string-append (trim (* 100.0 v) n) " in 100")))
(define (per k) (lambda (v) (format "~a in ~a" (trim (* v k) 1) (commas k))))
(define (trim v n)
  (define k (expt 10 n))
  (define r (/ (round (* v k)) k))
  (define s (number->string (if (zero? n) (inexact->exact (round r)) (exact->inexact r))))
  (regexp-replace #rx"\\.0$" s ""))
(define (commas n)
  (let loop ([s (number->string n)])
    (if (<= (string-length s) 3) s
        (string-append (loop (substring s 0 (- (string-length s) 3))) ","
                       (substring s (- (string-length s) 3))))))
(define (plain n) (lambda (v) (trim v n)))

(define OPTIONS
  (list
   ;; I ----------------------------------------------------------------------
   (choose 'copy-kind '#:copy-kind "--copy-kind" 1 "The copy is" 'fair
           '((foul . "foul papers") (fair . "a fair copy") (print . "a printed book"))
           "What the compositor was handed: the author's own papers, a scribe's fair copy, or an earlier printed book. It decides what his eye can go wrong at, and how often.")
   (choose 'kind '#:kind "--kind" 1 "It is written in" 'auto
           '((auto . "judge by the copy") (verse . "verse") (prose . "prose") (drama . "a play"))
           "How the copy is to be set. Left to judge, the program reads the copy and decides.")
   (slide 'year '#:year "--year" 1 "Year of impression" #f 1560 1660 1
          "The scribal signs and the pointing are dated, so the year changes how the page is spelt. Left unsaid, it is taken from the document, or is 1600."
          #:none "unsaid")
   (tick 'prepare? '#:prepare-copy? "--no-copy-preparation" 1 "The corrector marks up the copy first" #t
         "Before it goes to the frames the corrector imposes the habits of the house on the copy. Without this, every peculiarity of the copy reaches the compositor.")
   (choose 'cast-off-method '#:cast-off-method "--cast-off-method" 1 "Cast off by" 'pages
           '((pages . "pages, as Smith") (breaks . "breaks, as Moxon"))
           "How the copy is measured out before setting. Smith bounds the error at one page. Moxon settles it only at a break in the text, with no crowding to hide it.")
   (slide 'cast-off '#:cast-off "--cast-off" 1 "Accuracy of casting off" 0.93 0.5 1.0 0.01
          "How nearly the copy was measured out. Where it was misjudged, pages are crowded or spun out to make the text meet."
          #:shown (pct 0))
   (tick 'contents? '#:contents? "--no-contents" 1 "Make a table of contents" #t
         "Builds a table from the headings of the document, where it has any, and sets it among the preliminaries.")
   (tick 'find-prelims? '#:find-prelims? "--guess-prelims" 1 "Guess at the preliminaries" #f
         "Experimental. Where the document does not say which parts are front matter, guess from a list of period headings. It is unreliable on anything but early copy.")
   ;; II ---------------------------------------------------------------------
   (choose 'format '#:fmt-name "--format" 2 "Format" "quarto"
           '(("folio" . "folio") ("folio6" . "folio in sixes") ("quarto" . "quarto") ("octavo" . "octavo"))
           "How many times the sheet is folded: once for a folio, twice for a quarto, three times for an octavo. A folio in sixes quires three sheets together, as the Shakespeare Folio does.")
   (choose 'paper '#:paper-name "--paper" 2 "Paper" "foolscap"
           '(("pot" . "pot") ("foolscap" . "foolscap") ("crown" . "crown") ("demy" . "demy") ("royal" . "royal"))
           "The sheet the house buys, from pot (390 by 310 millimetres) to royal (600 by 460). The sizes are Gaskell's.")
   (choose 'order '#:order "--order" 2 "Set by" "formes"
           '(("formes" . "formes") ("seriatim" . "seriatim"))
           "By formes, the pages that print together are set together, which needs the copy cast off. Seriatim, they are set in the order they are read.")
   (slide 'skeletons '#:skeletons "--skeletons" 2 "Skeleton formes" 2 1 6 1
          "The running titles and rules are kept standing and moved from forme to forme. How many sets the house keeps in use.")
   (slide 'paging-error '#:paging-error "--paging-error" 2 "Mistakes in the paging" 0.04 0.0 1.0 0.01
          "How freely the page numbers go wrong." #:shown (pct 0))
   (choose 'prelim-style '#:prelim-style "--prelim-signatures" 2 "Preliminaries signed" #f
           '((#f . "as it falls out") (stars . "* ** ***") (symbols . "* † ‡ §") (pilcrow . "¶ ¶¶")
             (lower . "a b c") (english . "A, text from B") (continuous . "straight through") (unsigned . "not at all"))
           "How the leaves before the text are signed. Left to fall out, it is drawn in the proportions the period shows.")
   (tick 'jaggard? '#:jaggard? "--jaggard-alphabet" 2 "Jaggard's alphabet of twenty letters" #f
         "Signs the gatherings from the twenty letters Jaggard used, leaving out X, Y and Z.")
   ;; III --------------------------------------------------------------------
   (choose 'condition '#:condition "--fount" 3 "The fount is" 'used
           '((new . "new cast") (used . "used") (worn . "worn") (foul . "foul"))
           "The condition of the type. The worse it is, the more letters print from a damaged face or come out of the wrong box.")
   (slide 'case-scale '#:case-scale "--case-scale" 3 "Size of the fount" 1.0 0.3 2.0 0.05
          "How much type the house has. Below 1 the boxes run short, and letters are laid face down or others set in their place until the proof."
          #:shown (lambda (v) (string-append "× " (trim v 2))))
   (slide 'standing '#:formes-standing "--formes-standing" 3 "Formes kept standing" 2 1 8 1
          "How many formes of type stand set before any is distributed back to the case. The more that stand, the less there is to set with.")
   (tick 'long-s? '#:long-s? "--no-long-s" 3 "Set the long ſ" #t
         "Sets ſ for s at the beginning and middle of words, by the custom of the case.")
   (opt 'old-uv? '#:modern-uv? "--modern-uv" 3 'tick "Set v and u, i and j by the old rule"
        "Sets v at the head of a word and u within it, and i for j. Without it the modern letters are kept."
        #t #f #f #f #f #f #f)
   (tick 'scribal? '#:scribal? "--no-scribal" 3 "Set the scribal signs" #t
         "The stroke over a vowel for m or n, yᵉ for the, wᶜʰ for which. They grow rarer as the years go on.")
   ;; IV ---------------------------------------------------------------------
   (opt 'compositors '#:compositors "--compositors" 4 'men "At the frames"
        "Who is setting the book. Choose one or more; they take turns in the order chosen. Two men of like habits are hard to tell apart afterwards, which is part of the interest."
        '("A" "B") #f #f #f
        '(("A" . "A, a steady journeyman who keeps the older, fuller forms")
          ("B" . "B, fast and free with his copy; abbreviates readily")
          ("C" . "C, A's man for do and go but B's for heere")
          ("D" . "D, his preferences are A's, but he lets the copy stand")
          ("E" . "E, the prentice; follows his copy, and errs oftenest")
          ("OkesB" . "Okes's B, principal workman on the Lear quarto")
          ("OkesC" . "Okes's C, the second hand; avoids the apostrophe"))
        #f #f)
   (slide 'stint '#:stint-sheets "--stint-sheets" 4 "Sheets to a stint" #f 1 12 1
          "How many sheets a man sets before the frame changes hands. Left to the house, it follows from how many men there are."
          #:none "as the house")
   (slide 'seed '#:seed "--seed" 4 "The seed" 1623 1 9999 1
          "Every accident is drawn from this number. The same seed with the same settings prints the same book; another seed prints another, by the same men.")
   ;; V ----------------------------------------------------------------------
   (slide 'mis-point '#:mis-point "--mis-point" 5 "Stops mistaken" MIS-POINT-RATE 0.0 0.05 0.0001
          "How often a stop is dropped, changed, or set where the copy has none." #:shown (per 10000))
   (slide 'mis-space '#:mis-space "--mis-space" 5 "Spacing mistaken" MIS-SPACE-RATE 0.0 0.05 0.0001
          "How often two words are run together, or a space falls inside one." #:shown (per 10000))
   (slide 'mis-transpose '#:mis-transpose "--mis-transpose" 5 "Words transposed" MIS-TRANSPOSE-RATE 0.0 0.05 0.0001
          "How often a word is set the wrong way round with the next." #:shown (per 10000))
   (slide 'mis-drop '#:mis-drop "--mis-drop" 5 "Words left out" MIS-DROP-RATE 0.0 0.05 0.0001
          "How often he passes a word over and never sets it." #:shown (per 10000))
   (slide 'mis-resume '#:mis-resume "--mis-resume" 5 "Place lost between pages" MIS-RESUME-RATE 0.0 1.0 0.01
          "How often, taking up his copy after finishing a page, he mistakes where he left off, and drops or doubles a word or two."
          #:shown (pct 0))
   ;; VI ---------------------------------------------------------------------
   (slide 'edition '#:edition "--edition" 6 "Sheets printed" 750 50 3000 50
          "How many of each sheet are worked off. The Cambridge accounts show from 400 to 820.")
   (slide 'impression-faults '#:impression-faults "--impression-faults" 6 "Faults of impression" IMPRESSION-FAULT-RATE 0.0 0.1 0.001
          "How often, for each line, a space rises and prints or a letter stands proud of the rest." #:shown (per 1000))
   (slide 'presses '#:presses "--presses" 6 "Presses in the house" #f 0.5 6 0.5
          "Experimental. With a press-room, type comes back to the case only when the sheets have been worked off. A half is a press with one man at it. Left out, type is free as soon as a forme is sent."
          #:none "not reckoned" #:shown (plain 1))
   (words 'concurrent '#:concurrent "--concurrent" 6 "Other work in hand" ""
          "Other books printing in the same house, as a list of sheets, for example 40, 25, 12. They share the type case and leave less of it for this book."
          #:none "none")
   ;; VII --------------------------------------------------------------------
   (slide 'proof-rate '#:proof-rate "--proof-rate" 7 "Formes proofed" PROOF-RATE 0.0 1.0 0.01
          "The chance that a forme is proofed and corrected while the press is working. Hinman's count of the Folio gives 22 in 100."
          #:shown (pct 0))
   (slide 'first-proof '#:first-proof "--first-proof" 7 "Proofed before the run" 0.0 0.0 1.0 0.05
          "The chance that a proof is pulled before any sheet is worked off. Faults caught then leave no trace in any copy."
          #:shown (pct 0))
   (slide 'cancel-rate '#:cancel-rate "--cancel-rate" 7 "Faults worth a cancel" 0.0 0.0 1.0 0.01
          "The chance that a fault which escaped the proof is thought worth cutting out the leaf and printing another."
          #:shown (pct 0))
   (slide 'cancels '#:cancels "--cancels" 7 "Leaves cancelled besides" 0 0 8 1
          "Leaves cut out and replaced for reasons outside the simulation, as by a censor.")
   (tick 'imprint-change? '#:imprint-change? "--imprint-change" 7 "Re-issue under another bookseller" #f
         "Some copies go out with the title-leaf replaced and another bookseller's name upon it.")
   ;; VIII -------------------------------------------------------------------
   (slide 'copies '#:copies "--copies" 8 "Copies made up" 4 1 24 1
          "How many finished copies are taken from the heaps for you to collate. Each is a different mixture of corrected and uncorrected sheets.")
   (slide 'heap-disorder '#:heap-disorder "--heap-disorder" 8 "Disorder in the heap" 0.15 0.0 1.0 0.05
          "How often a handful of drying sheets is laid back out of order. Without it, the copies are gathered exactly in the order they were printed."
          #:shown (pct 0))
   (slide 'binding-error '#:binding-error "--binding-error" 8 "Faults of the binder" BINDING-ERROR-RATE 0.0 0.5 0.01
          "For each gathering of each copy, the chance that it is misplaced, turned over, left out or sewn in twice."
          #:shown (pct 0))
   (slide 'discrimination '#:discrimination "--discrimination" 8 "The bibliographer's eye" DEFAULT-DISCRIMINATION 0.0 1.0 0.01
          "How finely the account can tell one damaged letter from another. It changes what the account can discover, and nothing in the book. The default is the best that has been done, by Hinman."
          #:shown (pct 0))
   ;; IX ---------------------------------------------------------------------
   (tick 'titlepage? '#:titlepage? "--no-titlepage" 9 "Print a title-page" #t
         "Sets a title-page of the period from the lines below.")
   (words 'title '#:title "--title" 9 "Running title" "THE HISTORY"
          "The words at the head of every page, until the document comes to a heading of its own. After that the heading is used, as the Folio puts the name of each play over its pages.")
   (words 'book-title '#:book-title "--book-title" 9 "Title" "" #:none "from the document"
          "The title as set on the title-page. What the document says of itself is preferred where it has anything to say.")
   (words 'author '#:author "--author" 9 "Author" "" #:none "from the document"
          "The author, as named on the title-page.")
   (words 'printer '#:printer "--printer" 9 "Printed by" "" #:choices PRINTERS #:none "chosen by the house"
          "The printer in the imprint. The names offered are real printers of the time; press the hand to be given another, or write your own.")
   (words 'publisher '#:publisher "--publisher" 9 "To be sold by" "" #:choices PUBLISHERS #:none "chosen by the house"
          "The bookseller in the imprint. The names offered are real booksellers of the time.")
   ;; X: looking only ---------------------------------------------------------
   (choose 'letters #f "--modern-spelling" 10 "Shew the letters" 'set
           '((set . "as set") (plain . "without the old conventions") (modern . "in modern spelling"))
           "As set shews the type that stood in the forme. The second takes away the long ſ and the old u and v. The third gives the regular spelling where the record has one. The words keep their places.")
   (slide 'ink #f #f 10 "Blackness of the ink" 0.9 0.4 1.0 0.02 "How dark the ink is on the paper." #:shown (pct 0))
   (slide 'squeeze #f #f 10 "Weight of the pull" 0.35 0.0 1.0 0.05
          "A heavier pull spreads the ink at the edges of the letters." #:shown (pct 0))
   (slide 'mottle #f #f 10 "Unevenness of the inking" 0.45 0.0 1.0 0.05
          "How unevenly the ink-balls were dabbed upon the type." #:shown (pct 0))
   (slide 'bite #f #f 10 "Bite into the paper" 0.4 0.0 1.0 0.05
          "How deeply the type is pressed into the damped sheet." #:shown (pct 0))
   (slide 'through #f #f 10 "Shew-through" 0.3 0.0 1.0 0.05
          "How much of the print on the other side of the leaf is seen through it." #:shown (pct 0))
   (choose 'tone #f #f 10 "Paper" 'cream
           '((white . "fresh") (cream . "mellow") (brown . "browned") (grey . "grey"))
           "The colour of the paper as it is shewn.")
   (slide 'laid #f #f 10 "Laid and chain lines" 0.5 0.0 1.0 0.05
          "The marks of the papermaker's mould. The chains run up a folio or an octavo leaf and across a quarto's, because of the folding." #:shown (pct 0))
   (slide 'foxing #f #f 10 "Foxing and stains" 0.2 0.0 1.0 0.05 "The marks of age." #:shown (pct 0))
   (tick 'marks #f #f 10 "Mark the departures from copy" #f
         "Underlines every word that does not stand as the copy had it, in a colour for its cause. Rest upon a word to be told what befell it.")
   (tick 'damage-marks #f #f 10 "Ring the damaged letters" #f
         "Rings every letter printed from a type that could be known again by its injury.")
   (tick 'numbers #f "--numbers" 10 "Number every fifth line" #f
         "Line numbers in the margin. They are not part of the book.")
   (choose 'table #f #f 10 "The table is covered in" 'marbled
           '((marbled . "marbled paper") (baize . "green baize") (stone . "slate"))
           "What the open book lies upon.")
   ;; XI ---------------------------------------------------------------------
   (tick 'out-pdf #f #f 11 "The leaves, as a PDF" #t
         "Every leaf at its true size, black upon white, in the Fell types, for printing or keeping.")
   (tick 'out-html #f "--html" 11 "The facsimile, as a web page" #t
         "The project's own facsimile, with its make-up, its evidence and its copies, to be opened in a browser.")
   (tick 'out-fell #f "--font-file" 11 "Set that web page in the Fell types" #t
         "Sends the Fell roman along with the web page. Otherwise it is shewn in the face the facsimile asks for, where the reader has it.")
   (tick 'out-xslt #f "--xslt" 11 "A plain reading text, as a web page" #f
         "Made from the record by a stylesheet. It needs a stylesheet processor on this computer, which Windows has.")
   (choose 'out-layout #f "--layout" 11 "In the reading text, pair the leaves" "opening"
           '(("opening" . "as an opening") ("leaf" . "as a leaf"))
           "As an opening, a left page stands beside the right page that faces it. As a leaf, the two sides of one leaf stand together.")
   (slide 'out-copies #f "--copy-texts" 11 "Copies written out as text" 4 0 24 1
          "How many of the made-up copies are written out, each in a file of its own, to be collated by eye.")))

(define (opt-of id) (or (findf (lambda (o) (eq? (opt-id o) id)) OPTIONS)
                        (error 'options "no such option: ~a" id)))
(define (options-in n) (filter (lambda (o) (= (opt-chapter o) n)) OPTIONS))

(define values-now (make-hasheq))
(define on-option-change (make-parameter void))
(define (value-of id) (hash-ref values-now id (lambda () (opt-default (opt-of id)))))
(define (set-value! id v)
  (unless (equal? v (value-of id))
    (hash-set! values-now id v)
    ((on-option-change) (opt-of id))))
(define (opt-changed? o) (not (equal? (value-of (opt-id o)) (opt-default o))))
(define (reset-chapter! n)
  (for ([o (in-list (options-in n))]) (set-value! (opt-id o) (opt-default o))))
(define (reset-all!) (for ([o (in-list OPTIONS)]) (set-value! (opt-id o) (opt-default o))))

(define (value->text o [v (value-of (opt-id o))])
  (cond [(and (not v) (opt-none o)) (opt-none o)]
        [(opt-shown o) => (lambda (f) (f v))]
        [(number? v) (trim (exact->inexact v) 2)]
        [else (format "~a" v)]))

;; What to hand to `run-handpress', as an association list from keyword names.
;; Strings left empty mean the argument is not given at all.
(define (engine-arguments)
  (for*/list ([o (in-list OPTIONS)] #:when (opt-kw o)
              [v (in-value (convert o (value-of (opt-id o))))]
              #:unless (eq? v 'omit))
    (cons (keyword->string (opt-kw o)) v)))
(define (convert o v)
  (case (opt-id o)
    [(old-uv?) (not v)]
    [(compositors) (string-join (if (null? v) '("A") v) ",")]
    [(concurrent)
     (for*/list ([x (in-list (regexp-match* #px"[0-9]+" v))]
                 [n (in-value (string->number x))] #:when (positive? n)) n)]
    [(title) (if (string=? (string-trim v) "") "THE HISTORY" v)]
    [(book-title author printer publisher) (if (string=? (string-trim v) "") 'omit (string-trim v))]
    [else v]))

;; --- keeping them ------------------------------------------------------------
(define (settings->datum)
  (for/list ([o (in-list OPTIONS)] #:when (opt-changed? o))
    (list (opt-id o) (value-of (opt-id o)))))

;; A settings file may have been edited or made by another version, so a row is
;; taken only if it names a control and holds something that control could hold.
(define (datum->settings! d)
  (reset-all!)
  (when (list? d)
    (for ([row (in-list d)])
      (when (and (list? row) (= (length row) 2))
        (define o (findf (lambda (o) (eq? (opt-id o) (car row))) OPTIONS))
        (when (and o (fits? o (cadr row))) (set-value! (opt-id o) (cadr row)))))))
(define (fits? o v)
  (case (opt-kind o)
    [(slide) (or (and (not v) (opt-none o) #t) (and (real? v) (<= (opt-lo o) v (opt-hi o))))]
    [(tick) (boolean? v)]
    [(choose) (and (assoc v (opt-choices o)) #t)]
    [(words) (string? v)]
    [(men) (and (list? v) (pair? v) (andmap (lambda (x) (and (assoc x (opt-choices o)) #t)) v))]
    [else #f]))

(module+ test
  (require rackunit)
  (define-runtime-path main-file "../main.rkt")
  ;; Flags the window answers in some other way than by a control in a chapter.
  (define ELSEWHERE
    '(("--out" . "the folder chosen when the book is sent out")
      ("--tei" . "always written, being what the window draws from")
      ("--font" . "the Fell types, with --font-file") ("--fit" . "measured for the Fell types")
      ("--pages" . "the window turns pages")
      ("--witness" . "the copy chosen under the book")
      ("--quiet" . "nothing is printed to a terminal")))
  (define flags
    (remove-duplicates
     (map cadr (regexp-match* #px"\\[\\((?:\"-[a-z]\" )?\"(--[a-z-]+)\"\\)" (file->string main-file)
                              #:match-select values))))
  (check-true (> (length flags) 50) "main.rkt was read")
  (for ([f (in-list flags)])
    (check-true (or (and (assoc f ELSEWHERE) #t)
                    (and (findf (lambda (o) (equal? (opt-flag o) f)) OPTIONS) #t))
                (format "~a can be set from the window" f)))
  (check-equal? (length OPTIONS) (length (remove-duplicates (map opt-id OPTIONS))))
  (for ([o (in-list OPTIONS)])
    (check-true (fits? o (opt-default o)) (format "~a's default is one it allows" (opt-id o))))
  (set-value! 'seed 7) (set-value! 'format "folio")
  (define d (settings->datum))
  (reset-all!) (check-equal? (value-of 'seed) 1623)
  (datum->settings! d) (check-equal? (value-of 'format) "folio")
  (datum->settings! '((seed -4) (format "scroll") (nonsense 1) 9))
  (check-equal? (value-of 'seed) 1623 "a value out of range is not taken")
  (check-equal? (value-of 'format) "quarto"))
