#lang racket/base
;;; The type the app is set in.
;;;
;;; The Fell types travel with the program and are lent to this process only:
;;; nothing is installed in Windows, and nothing is left behind. It has to
;;; happen before racket/draw first looks at what faces there are, which is why
;;; this module is required ahead of everything that draws.

(require ffi/unsafe racket/runtime-path racket/class racket/draw racket/list)

(provide ROMAN ITALIC-FACE SMALLCAPS FLOWERS-1 FLOWERS-2
         roman italic smallcaps flowers-1 flowers-2 have-fell?)

(define-runtime-path rm "type/IMFeENrm28P.otf")
(define-runtime-path it "type/IMFeENit28P.otf")
(define-runtime-path sc "type/IMFeENsc28P.otf")
(define-runtime-path f1 "type/FeFlow1.otf")
(define-runtime-path f2 "type/FeFlow2.otf")

(define FR_PRIVATE #x10)

(when (eq? (system-type) 'windows)
  (define add (get-ffi-obj "AddFontResourceExW" (ffi-lib "gdi32")
                           (_fun _string/utf-16 _uint32 _pointer -> _int)))
  (for ([p (in-list (list rm it sc f1 f2))])
    (add (path->string (simplify-path (path->complete-path p))) FR_PRIVATE #f)))

;; Elsewhere the faces must be installed, and where they are not the app is
;; plainer but still works.
(define faces (get-face-list))
(define (or-face wanted fallback) (if (member wanted faces) wanted fallback))
(define have-fell? (and (member "IM FELL English" faces) #t))
(define ROMAN       (or-face "IM FELL English" "Palatino Linotype"))
(define ITALIC-FACE ROMAN)
(define SMALLCAPS   (or-face "IM FELL English SC" ROMAN))
(define FLOWERS-1   (and (member "IM FELL FLOWERS 1" faces) "IM FELL FLOWERS 1"))
(define FLOWERS-2   (and (member "IM FELL FLOWERS 2" faces) "IM FELL FLOWERS 2"))

(define cache (make-hash))
(define (get face style size)
  (hash-ref! cache (list face style size)
             (lambda ()
               (make-font #:face (or face ROMAN) #:family 'roman #:style style
                          #:size (exact->inexact size) #:size-in-pixels? #t
                          #:smoothing 'partly-smoothed #:hinting 'unaligned))))
(define (roman s) (get ROMAN 'normal s))
(define (italic s) (get ITALIC-FACE 'italic s))
(define (smallcaps s) (get SMALLCAPS 'normal s))
(define (flowers-1 s) (get FLOWERS-1 'normal s))
(define (flowers-2 s) (get FLOWERS-2 'normal s))
