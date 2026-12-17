#lang racket/base
;;; Printing, in a place of its own.
;;;
;;; The work is done on another processor so that the window stays alive. Nearly
;;; all the time of a short run is spent loading the engine (seven seconds,
;;; against less than one to set and print a scene), so the place is opened once
;;; and kept waiting. Every parameter the engine leaves set behind it is set
;;; again at the start of the next run, so a warm press prints what a cold one
;;; does; the test at the foot holds it to that.

(require racket/place racket/runtime-path (for-syntax racket/base))
(provide open-press send-job)

(define-runtime-module-path-index press-module "../main.rkt")
(define-runtime-module-path-index record-module "record.rkt")

;; Messages back, each a list headed by the number of the job it answers:
;;   (0 ready)  (n stage text)  (n report lines)  (n ok record)  (n failed text)
(define (open-press)
  (place ch
    (define quiet (open-output-nowhere))
    (parameterize ([current-output-port quiet] [current-error-port quiet])
      (define run (dynamic-require press-module 'run-handpress))
      (define read-record (dynamic-require record-module 'read-record))
      (place-channel-put ch (list 0 'ready))
      (let loop ()
        (define job (place-channel-get ch))
        (define n (car job))
        (define (say . m) (place-channel-put ch (cons n m)))
        (with-handlers ([(lambda (e) #t)
                         (lambda (e) (say 'failed (if (exn? e) (exn-message e) (format "~a" e))))])
          (define input (cadr job))
          (define out (caddr job))
          (define kws (sort (map (lambda (p) (cons (string->keyword (car p)) (cdr p)))
                                 (cons (cons "out" out) (cadddr job)))
                            keyword<? #:key car))
          (say 'stage "setting and printing")
          (keyword-apply run (map car kws) (map cdr kws) (list input))
          (say 'stage "gathering the sheets")
          (define stem
            (let-values ([(b name d) (split-path input)])
              (path->string (path-replace-extension name #""))))
          (define (file suffix) (build-path out (string-append stem suffix)))
          (say 'report
               (call-with-input-file (file ".report.txt")
                 (lambda (i) (let loop ([acc '()])
                               (define l (read-line i 'any))
                               (if (eof-object? l) (reverse acc) (loop (cons l acc)))))))
          (say 'ok (read-record (file ".tei.xml"))))
        (loop)))))

(define (send-job press n input out args)
  (place-channel-put press (list n input out args)))

(require racket/port)

(module+ test
  (require rackunit racket/file "options.rkt")
  (define-runtime-path sample "../samples/hamlet.txt")
  (define dir (make-temporary-file "handpress-app~a" 'directory))
  (define p (open-press))
  (check-equal? (place-channel-get p) '(0 ready))
  (define (print! n sub)
    (define out (build-path dir sub))
    (make-directory* out)
    (send-job p n (path->string (simplify-path sample)) (path->string out)
              (append (engine-arguments) '(("quiet?" . #t) ("tei?" . #t) ("copy-texts" . 0))))
    (let loop ()
      (define m (place-channel-get p))
      (cond [(memq (cadr m) '(ok failed))
             (check-equal? (cadr m) 'ok (format "~a" (if (eq? (cadr m) 'failed) (caddr m) "")))
             (file->string (build-path out "hamlet.tei.xml"))]
            [else (loop)])))
  (define first-time (print! 1 "a"))
  (set-value! 'copy-kind 'foul) (set-value! 'seed 99) (set-value! 'discrimination 0.9)
  (define other (print! 2 "b"))
  (check-false (equal? first-time other) "the controls reach the engine")
  (reset-all!)
  (check-equal? (print! 3 "c") first-time "a warm press prints what a cold one does")
  (place-kill p)
  (delete-directory/files dir))
