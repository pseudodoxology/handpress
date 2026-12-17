#lang racket/base
;;; Makes the Hand-Press into a program that needs no Racket:
;;;
;;;   racket app/build.rkt [FOLDER]        (a new or an earlier build's folder)
;;;
;;; Without a folder it goes to handpress-app in the user's own folder.
(require racket/class racket/draw racket/file racket/list racket/system racket/runtime-path
         file/ico "type.rkt" "ornament.rkt" compiler/find-exe)
(define-runtime-path main "main.rkt")
(define-runtime-path samples "../samples")

;; The mark: a red block, as of a factotum, with the house's letter in it.
(define (mark n)
  (define bm (make-bitmap n n))
  (define dc (new bitmap-dc% [bitmap bm]))
  (send dc set-smoothing 'smoothed)
  (send dc scale (/ n 64.0) (/ n 64.0))
  (send dc set-pen "black" 0 'transparent)
  (send dc set-brush RED 'solid) (send dc draw-rounded-rectangle 1 1 62 62 5)
  (when (>= n 32)
    (send dc set-brush "black" 'transparent) (send dc set-pen PAPER 1.3 'solid)
    (send dc draw-rectangle 5 5 54 54))
  (txt dc "H" 32 (if (>= n 32) 48 52) (roman (if (>= n 32) 50 64)) PAPER 'centre)
  (send dc set-bitmap #f)
  (define b (make-bytes (* 4 n n)))
  (send bm get-argb-pixels 0 0 n n b)
  b)

(module+ main
  (define args (current-command-line-arguments))
  (define dest (if (positive? (vector-length args))
                   (path->complete-path (vector-ref args 0))
                   (build-path (find-system-path 'home-dir) "handpress-app")))
  (define name "Hand-Press.exe")
  (when (and (directory-exists? dest) (pair? (directory-list dest)) (not (file-exists? (build-path dest name))))
    (error 'build "~a holds something else, so nothing was written there" dest))
  (define tmp (make-temporary-file "handpress-build~a" 'directory))
  (define ico (build-path tmp "hand-press.ico"))
  (write-icos (for/list ([n '(16 24 32 48 64 128 256)]) (argb->ico n n (mark n) #:depth 32)) ico)
  (define exe (build-path tmp name))
  (define (raco . as) (unless (apply system* (find-exe) "-N" "raco" "-l-" "raco" as) (error 'build "raco ~a failed" (car as))))
  (raco "make" main)
  (raco "exe" "--gui" "--ico" ico "-o" exe main)
  (define new (build-path tmp "made"))
  (raco "distribute" new exe)
  ;; the engine's scripts come along with the one it uses; their leavings need not
  (for ([d (in-list (find-files (lambda (f) (regexp-match? #rx"__pycache__$" (path->string f))) new))])
    (delete-directory/files d))
  ;; made whole before the earlier one is touched
  (when (directory-exists? dest) (delete-directory/files dest))
  (copy-directory/files new dest)
  (delete-directory/files tmp)
  (printf "~a\n" (build-path dest name)))
