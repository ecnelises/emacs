;;; tibetan.el --- support for Tibetan language -*- coding: utf-8; lexical-binding: t; -*-

;; Copyright (C) 1997, 2001-2026 Free Software Foundation, Inc.
;; Copyright (C) 1997, 1998, 1999, 2000, 2001, 2002, 2003, 2004, 2005,
;;   2006, 2007, 2008, 2009, 2010, 2011
;;   National Institute of Advanced Industrial Science and Technology (AIST)
;;   Registration Number H14PRO021
;; Copyright (C) 2003
;;   National Institute of Advanced Industrial Science and Technology (AIST)
;;   Registration Number H13PRO009

;; Author: Toru TOMABECHI <Toru.Tomabechi@orient.unil.ch>
;; Created: Feb. 17. 1997
;; Keywords: multilingual, Tibetan, i18n

;; This file is part of GNU Emacs.

;; GNU Emacs is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; GNU Emacs is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.

;;; History:

;; 1997.03.13 Modification for special signs and punctuation.

;;; Commentary:

;; Legacy charset identifiers are escaped in Lisp literals.

;;; Code:

;;; Tibetan Character set.
;;; \x2130 -- \x234a is a subset of Unicode v.2 \x0f00 - \x0fb9
;;; with a slight modification. And there are some subjoined
;;; consonants which are not specified in Unicode.
;;; I hope I can add missing characters later.
;;;
;;;     00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F
;;;2120 // \x190000 \x190001 \x190002 \x190003 \x190004 \x190005 \x190006 \x190007 \x190008 \x190009 \x19000a \x19000b \x19000c \x19000d \x19000e ; obsolete glyphs (2123-5)
;;;2130 ༀ ༁ ༂ ༃ ༄ ༅ ༆ ༇ ༈ ༉ ༊ ་ ༌ ། ༎ ༏ ; Punctuation,
;;;2140 ༐ ༑ ༒ ༓ ༔ ༕ ༖ ༗ ༘ ༙ ༚ ༛ ༜ ༝ ༞ ༟ ; Digits and
;;;2150 ༠ ༡ ༢ ༣ ༤ ༥ ༦ ༧ ༨ ༩ ༪ ༫ ༬ ༭ ༮ ༯ ; Special signs.
;;;2160 ༰ ༱ ༲ ༳ ༴ ༵ ༶ ༷ ༸ ༹ ༺ ༻ ༼ ༽ ༾ ༿ ;
;;;2170 \x19004f \x190050 \x190051 \x190052 \x190053 \x190054 \x190055 \x190056 \x190057 \x190058 \x190059 \x19005a \x19005b \x19005c \x19005d // ;
;;;
;;;     00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F
;;;2220 // ཀ ཁ ག གྷ ང ཅ ཆ ཇ \x190066 ཉ ཊ ཋ ཌ ཌྷ ཎ ; Base consonants
;;;2230 ཏ ཐ ད དྷ ན པ ཕ བ བྷ མ ཙ ཚ ཛ ཛྷ ཝ ཞ ; and
;;;2240 ཟ འ ཡ ར ལ ཤ ཥ ས ཧ ཨ ཀྵ ཪ \x190089 \x19008a \x19008b \x19008c ; Vowel signs.
;;;2250 \x19008d \x19008e ཱ ི ཱི ུ ཱུ ྲྀ ཷ ླྀ ཹ ེ ཻ ོ ཽ ཾ ; (\x2251 = vowel a)
;;;2260 ཿ ྀ ཱྀ ྂ ྃ ྄ ྅ ྆ ྇ ྈ ྉ ྊ ྋ \x1900aa \x1900ab \x1900ac ; Long vowels and
;;;2270 \x1900ad \x1900ae \x1900af \x1900b0 \x1900b1 \x1900b2 \x1900b3 \x1900b4 \x1900b5 \x1900b6 \x1900b7 \x1900b8 \x1900b9 \x1900ba \x1900bb // ; vocalic r, l ARE
;;;                                                     ; atomically
;;;                                                     ; encoded.
;;;     00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F
;;;2320 // ྐ ྑ ྒ ྒྷ ྔ ྕ ྖ ྗ \x1900c4 ྙ ྚ ྛ ྜ ྜྷ ྞ ; Subjoined consonants
;;;2330 ྟ ྠ ྡ ྡྷ ྣ ྤ ྥ ྦ ྦྷ ྨ ྩ ྪ ྫ ྫྷ ྭ ྮ ;
;;;2340 ྯ ྰ ྱ ྲ ླ ྴ ྵ ྶ ྷ ྸ ྐྵ ྺ ྻ ྼ \x1900e9 ྾ ;
;;;2350 ྿ ࿀ ࿁ ࿂ ࿃ ࿄ ࿅ ࿆ ࿇ ࿈ ࿉ ࿊ ࿋ ࿌ \x1900f9 \x1900fa ; Hereafter, the chars
;;;2360 ࿏ \x1900fc \x1900fd \x1900fe \x1900ff \x190100 \x190101 \x190102 \x190103 \x190104 \x190105 \x190106 \x190107 \x190108 \x190109 \x19010a ; are not specified
;;;2370 \x19010b \x19010c \x19010d \x19010e \x19010f \x190110 \x190111 \x190112 \x190113 \x190114 \x190115 \x190116 \x190117 \x190118 \x190119 // ; in Unicode.
;;;
;;;     00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F
;;;2420 // \x19011a \x19011b \x19011c \x19011d \x19011e \x19011f \x190120 \x190121 \x190122 \x190123 \x190124 \x190125 \x190126 \x190127 \x190128 ; Precomposed
;;;2430 \x190129 \x19012a \x19012b \x19012c \x19012d \x19012e \x19012f \x190130 \x190131 \x190132 \x190133 \x190134 \x190135 \x190136 \x190137 \x190138 ; consonants for
;;;2440 \x190139 \x19013a \x19013b \x19013c \x19013d \x19013e \x19013f \x190140 \x190141 \x190142 \x190143 \x190144 \x190145 \x190146 \x190147 \x190148 ; ordinary Tibetan.
;;;2450 \x190149 \x19014a \x19014b \x19014c \x19014d \x19014e \x19014f \x190150 \x190151 \x190152 \x190153 \x190154 \x190155 \x190156 \x190157 \x190158 ; They are decomposed
;;;2460 \x190159 \x19015a \x19015b \x19015c \x19015d \x19015e \x19015f \x190160 \x190161 \x190162 \x190163 \x190164 \x190165 \x190166 \x190167 \x190168 ; into base and
;;;2470 \x190169 \x19016a \x19016b \x19016c \x19016d \x19016e \x19016f \x190170 \x190171 \x190172 \x190173 \x190174 \x190175 \x190176 \x190177 // ; subjoined consonants
;;;                                                     ; when written on a
;;;     00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F ; file in Tibetan
;;;2520 // \x190178 \x190179 \x19017a \x19017b \x19017c \x19017d \x19017e \x19017f \x190180 \x190181 \x190182 \x190183 \x190184 \x190185 \x190186 ; coding system.
;;;2530 \x190187 \x190188 \x190189 \x19018a \x19018b \x19018c \x19018d \x19018e \x19018f \x190190 \x190191 \x190192 \x190193 \x190194 \x190195 \x190196 ;
;;;2540 \x190197 \x190198 \x190199 \x19019a \x19019b \x19019c \x19019d \x19019e \x19019f \x1901a0 \x1901a1 \x1901a2 \x1901a3 \x1901a4 \x1901a5 \x1901a6 ;
;;;2550 \x1901a7 \x1901a8 \x1901a9 \x1901aa \x1901ab \x1901ac \x1901ad \x1901ae \x1901af \x1901b0 \x1901b1 \x1901b2 \x1901b3 \x1901b4 \x1901b5 \x1901b6 ;
;;;2560 \x1901b7 \x1901b8 \x1901b9 \x1901ba \x1901bb \x1901bc \x1901bd \x1901be \x1901bf \x1901c0 \x1901c1 \x1901c2 \x1901c3 \x1901c4 \x1901c5 \x1901c6 ;
;;;2570 \x1901c7 \x1901c8 \x1901c9 \x1901ca \x1901cb \x1901cc \x1901cd \x1901ce \x1901cf \x1901d0 \x1901d1 \x1901d2 \x1901d3 \x1901d4 \x1901d5 // ;
;;;


(define-coding-system 'tibetan-iso-8bit
  "8-bit encoding for ASCII (MSB=0) and TIBETAN (MSB=1)."
  :coding-type 'iso-2022
  :mnemonic ?Q
  :designation [ascii tibetan nil nil]
  :charset-list '(ascii tibetan))

(define-coding-system-alias 'tibetan 'tibetan-iso-8bit)

(set-language-info-alist
 "Tibetan" '((charset tibetan tibetan-1-column)
	     (coding-system tibetan-iso-8bit)
	     (coding-priority iso-2022-7bit tibetan-iso-8bit)
	     (input-method . "tibetan-wylie")
	     (features tibet-util)
	     (documentation . t)
	     (sample-text . "Tibetan (བོད་སྐ\x19008eད་) ༄༅༅༎བཀྲ\x19008e་ཤིས་བདེ་ལེགས༎ཨོཾ་མ\x19008e་ཎི་པ\x19008eདྨེ་ཧའུྂ༎")))

;; `འ' is included in the pattern for subjoined consonants because we
;; treat it specially in tibetan-add-components.
;; modified by Tomabechi 1999/12/10
;; modified by Tomabechi 2000/06/08
;;          To allow infinite addition of vowels/modifiers
;;          as specified in Unicode v.3
;; འ is removed from the class of subjoined. Tomabechi 2000/06/08
;; (for Unicode support)
(defconst tibetan-composable-pattern
  "[ཀ-ཀྵཪ][ྐ-ྐྵྺྻྼ]*[཰\x19008eཱི-྄ཱཽྀྀ]*[ཾྂྃ྆-ྋ༙༵༷]*"
  "Regexp matching a composable sequence of Tibetan characters.")

;;;
;;; Definitions of conversion data.
;;;

(eval-and-compile

;;; alists for tibetan char <-> transcription conversion
;;; longer transcription should come first
(defconst tibetan-consonant-transcription-alist
  '(("tsh" . "ཚ")
    ("dzh" . "ཛྷ")
    ("kSH" . "ཀྵ")
    ("kh" . "ཁ")
    ("gh" . "གྷ")
    ("ng" . "ང")
    ("ch" . "ཆ")
    ("ny" . "ཉ")
    ("TH" . "ཋ")
    ("DH" . "ཌྷ")
    ("th" . "ཐ")
    ("dh" . "དྷ")
    ("ph" . "ཕ")
    ("bh" . "བྷ")
    ("ts" . "ཙ")
    ("dz" . "ཛ")
    ("zh" . "ཞ")
    ("sh" . "ཤ")
    ("SH" . "ཥ")
    ("k" . "ཀ")
    ("g" . "ག")
    ("c" . "ཅ")
    ("j" . "ཇ")
    ("T" . "ཊ")
    ("D" . "ཌ")
    ("N" . "ཎ")
    ("t" . "ཏ")
    ("d" . "ད")
    ("n" . "ན")
    ("p" . "པ")
    ("b" . "བ")
    ("m" . "མ")
    ("w" . "ཝ")
    ("z" . "ཟ")
    ("'" . "འ")
    ("y" . "ཡ")
    ("r" . "ར")
    ("l" . "ལ")
    ("s" . "ས")
    ("h" . "ཧ")
    ("H" . "ཧ")
    ("A" . "ཨ")
    ;; Added by Tomabechi 1999/12/10
    ("R" . "ཪ") ;; fixed form RA
    ))


(defconst tibetan-vowel-transcription-alist
  '(
    ;; Composite Vowels
    ;; Added by Tomabechi 2000/06/08
    ("frr" . "ཷ")
    ("fll" . "ཹ")
    ("fa" . "ཱ")
    ("fi" . "ཱི")
    ("fu" . "ཱུ")
    ("fr" . "ྲྀ")
    ("fl" . "ླྀ")
    ("fI" . "ཱྀ")
    ;; Normal Vowels
    ("ai" . "ཻ")
    ("au" . "ཽ")
    ("ee" . "ཻ")
    ("oo" . "ཽ")
    ("a" . "\x19008e")			; invisible vowel sign (\x2251)
    ("i" . "ི")
    ("u" . "ུ")
    ("e" . "ེ")
    ("o" . "ོ")
    ("E" . "ཻ")
    ("O" . "ཽ")
    ("I" . "ྀ")
    ("," . "྄")			; idem.
    ))

(defconst tibetan-modifier-transcription-alist
  '(("M" . "ཾ")
    ("~" . "ྂ")
    ("`" . "ྃ")
    ("x" . "ྈ")
    ("X" . "ྉ")
    ("v" . "྆")
    ("V" . "྇")
    ("q" . "ྊ")
    ("Q" . "ྋ")
    ("_/" . "༙")
    ("_o" . "༷")
    ("_O" . "༵")))

(defconst tibetan-precomposed-transcription-alist
  '(("phyw" . "\x190140")
    ("tshw" . "\x190122")
    ("rtsw" . "\x190185")
    ("khw" . "\x19011b")
    ("nyw" . "\x19011e")
    ("tsw" . "\x190121")
    ("zhw" . "\x190123")
    ("shw" . "\x190127")
    ("khy" . "\x19013a")
    ("phy" . "\x19013d")
    ("khr" . "\x19014a")
    ("thr" . "\x19014d")
    ("phr" . "\x190150")
    ("shr" . "\x190153")
    ("dzr" . "\x190157")
    ("grw" . "\x190158")
    ("rng" . "\x19017a")
    ("rny" . "\x19017c")
    ("rts" . "\x190182")
    ("rdz" . "\x190183")
    ("rgw" . "\x190184")
    ("rky" . "\x190187")
    ("rgy" . "\x190188")
    ("rmy" . "\x190189")
    ("lng" . "\x190199")
    ("sng" . "\x1901a9")
    ("sny" . "\x1901aa")
    ("sts" . "\x1901b1")
    ("sky" . "\x1901b7")
    ("sgy" . "\x1901b8")
    ("spy" . "\x1901b9")
    ("sby" . "\x1901ba")
    ("smy" . "\x1901bb")
    ("skr" . "\x1901c7")
    ("sgr" . "\x1901c8")
    ("snr" . "\x1901c9")
    ("spr" . "\x1901ca")
    ("sbr" . "\x1901cb")
    ("smr" . "\x1901cc")
    ("kw" . "\x19011a")
    ("gw" . "\x19011c")
    ("cw" . "\x19011d")
    ("tw" . "\x19011f")
    ("dw" . "\x190120")
    ("zw" . "\x190124")
    ("rw" . "\x190125")
    ("lw" . "\x190126")
    ("sw" . "\x190128")
    ("hw" . "\x190129")
    ("ky" . "\x190139")
    ("gy" . "\x19013b")
    ("py" . "\x19013c")
    ("by" . "\x19013e")
    ("my" . "\x19013f")
    ("kr" . "\x190149")
    ("gr" . "\x19014b")
    ("tr" . "\x19014c")
    ("dr" . "\x19014e")
    ("pr" . "\x19014f")
    ("brk" . "བ\x190178")
    ("brg" . "བ\x190179")
    ("brng" . "བ\x19017a")
    ("brj" . "བ\x19017b")
    ("brny" . "བ\x19017c")
    ("brt" .  "བ\x19017d")
    ("brd" . "བ\x19017e")
    ("brn" . "བ\x19017f")
    ("brts" . "བ\x190182")
    ("brdz" . "བ\x190183")
    ("brl" . "བ\x19015d")
    ("br" . "\x190151")
    ("mr" . "\x190152")
    ("sr" . "\x190154")
    ("hr" . "\x190155")
    ("jr" . "\x190156")
    ("kl" . "\x190159")
    ("gl" . "\x19015a")
    ("blt" . "བ\x19019c")
    ("bld" . "བ\x19019d")
    ("bl" . "\x19015b")
    ("zl" . "\x19015c")
    ("rl" . "\x19015d")
    ("sl" . "\x19015e")
    ("rk" . "\x190178")
    ("rg" . "\x190179")
    ("rj" . "\x19017b")
    ("rt" . "\x19017d")
    ("rd" . "\x19017e")
    ("rn" . "\x19017f")
    ("rb" . "\x190180")
    ("rm" . "\x190181")
    ("lk" . "\x190197")
    ("lg" . "\x190198")
    ("lc" . "\x19019a")
    ("lj" . "\x19019b")
    ("lt" . "\x19019c")
    ("ld" . "\x19019d")
    ("ln" . "\x190000")			; dummy \x2121
    ("lp" . "\x19019e")
    ("lb" . "\x19019f")
    ("lh" . "\x1901a0")
    ("sk" . "\x1901a7")
    ("sg" . "\x1901a8")
    ("st" . "\x1901ab")
    ("sd" . "\x1901ac")
    ("sn" . "\x1901ad")
    ("sp" . "\x1901ae")
    ("sb" . "\x1901af")
    ("sm" . "\x1901b0"))
  )


(defconst tibetan-subjoined-transcription-alist
 (eval-when-compile
  (sort
   (copy-sequence
	'(("+k"  . "ྐ")
	  ("+kh" . "ྑ")
	  ("+g"  . "ྒ")
	  ("+gh" . "ྒྷ")
	  ("+ng" . "ྔ")
	  ("+c"  . "ྕ")
	  ("+ch" . "ྖ")
	  ("+j"  . "ྗ")
	  ("+ny"  . "ྙ")
	  ("+T"  . "ྚ")
	  ("+TH" . "ྛ")
	  ("+D"  . "ྜ")
	  ("+DH" . "ྜྷ")
	  ("+N"  . "ྞ")
	  ("+t"  . "ྟ")
	  ("+th" . "ྠ")
	  ("+d"  . "ྡ")
	  ("+dh" . "ྡྷ")
	  ("+n"  . "ྣ")
	  ("+p"  . "ྤ")
	  ("+ph" . "ྥ")
	  ("+b"  . "ྦ")
	  ("+bh" . "ྦྷ")
	  ("+m"  . "ྨ")
	  ("+ts" . "ྩ")
	  ("+tsh" . "ྪ")
	  ("+dz" . "ྫ")
	  ("+dzh" . "ྫྷ")
	  ("+w"  . "ྭ")
	  ("+zh" . "ྮ")
	  ("+z"  . "ྯ")
	  ("+'"  . "ྰ")
	  ("+y"  . "ྱ")
	  ("+r"  . "ྲ")
	  ("+l"  . "ླ")
	  ("+sh" . "ྴ")
	  ("+SH" . "ྵ")
	  ("+s"  . "ྶ")
	  ("+h"  . "ྷ")
	  ("+A"  . "ྸ")
	  ("+kSH" . "ྐྵ")
	  ;; Added by Tomabechi 1999/12/10
	  ("+W" . "ྺ") ;; fixed form subscribed WA
	  ("+Y" . "ྻ") ;; fixed form subscribed YA
	  ("+R" . "ྼ") ;; fixed form subscribed RA
	  ))
   (lambda (x y) (> (length (car x)) (length (car y)))))))

;;;
;;; alist for Tibetan base consonant <-> subjoined consonant conversion.
;;;
(defconst tibetan-base-to-subjoined-alist
  '(("ཀ" . "ྐ")
    ("ཁ" . "ྑ")
    ("ག" . "ྒ")
    ("གྷ" . "ྒྷ")
    ("ང" . "ྔ")
    ("ཅ" . "ྕ")
    ("ཆ" . "ྖ")
    ("ཇ" . "ྗ")
    ("ཉ" . "ྙ")
    ("ཊ" . "ྚ")
    ("ཋ" . "ྛ")
    ("ཌ" . "ྜ")
    ("ཌྷ" . "ྜྷ")
    ("ཎ" . "ྞ")
    ("ཏ" . "ྟ")
    ("ཐ" . "ྠ")
    ("ད" . "ྡ")
    ("དྷ" . "ྡྷ")
    ("ན" . "ྣ")
    ("པ" . "ྤ")
    ("ཕ" . "ྥ")
    ("བ" . "ྦ")
    ("བྷ" . "ྦྷ")
    ("མ" . "ྨ")
    ("ཙ" . "ྩ")
    ("ཚ" . "ྪ")
    ("ཛ" . "ྫ")
    ("ཛྷ" . "ྫྷ")
    ("ཝ" . "ྭ")
    ("ཞ" . "ྮ")
    ("ཟ" . "ྯ")
    ("འ" . "ྰ")
    ("ཡ" . "ྱ")
    ("ར" . "ྲ")
    ("ལ" . "ླ")
    ("ཤ" . "ྴ")
    ("ཥ" . "ྵ")
    ("ས" . "ྶ")
    ("ཧ" . "ྷ")
    ("ཨ" . "ྸ")
    ("ཀྵ" . "ྐྵ")
    ;; Added by Tomabechi 1999/12/10
    ("ཪ" . "ྼ") ;; Fixed form RA (224B->234D)
    ))

;;; alist for Tibetan composite vowels (long i, vocalic r, etc.)
;;; New variable. created by Tomabechi 2000/06/08
(defconst tibetan-composite-vowel-alist
  '(;; LONG A
    ;; ("ཱ" . ((bc . tc) ?ཱ))
    ;; LONG I
    ("ཱི" . (?ཱ (tc . bc) ?ི))
    ;; LONG U
    ("ཱུ" . (?ཱ (bc . tc) ?ུ))
    ;; VOCALIC R
    ("ྲྀ" . (?ྲ (tc . bc) ?ྀ))
    ;; LONG VOCALIC R
    ("ཷ" . (?ྲ (bc . tc) ?ཱ (tc . bc) ?ྀ))
    ;; VOCALIC L
    ("ླྀ" . (?ླ (tc . bc) ?ྀ))
    ;;་LONG VOCALIC L
    ("ཹ" . (?ླ (bc . tc) ?ཱ (tc . bc) ?ྀ))
    ;; LONG REVERSE I
    ("ཱྀ" . (?ཱ (tc . bc) ?ྀ))
    ))



;;;
;;; alist for Tibetan consonantic components <-> precomposed glyph conversion.
;;; (includes some punctuation conversion rules)
;;;
(defconst tibetan-precomposition-rule-alist
  '(("ཕྱྭ" . "\x190140")
    ("གྲྭ" . "\x190158")
    ("ཚྭ" . "\x190122")
    ("རྩྭ" . "\x190185")
    ("རྒྭ" . "\x190184")
    ("རྐྱ" . "\x190187")
    ("རྒྱ" . "\x190188")
    ("རྨྱ" . "\x190189")
    ("སྐྱ" . "\x1901b7")
    ("སྒྱ" . "\x1901b8")
    ("སྤྱ" . "\x1901b9")
    ("སྦྱ" . "\x1901ba")
    ("སྨྱ" . "\x1901bb")
    ("སྐྲ" . "\x1901c7")
    ("སྒྲ" . "\x1901c8")
    ("སྣྲ" . "\x1901c9")
    ("སྤྲ" . "\x1901ca")
    ("སྦྲ" . "\x1901cb")
    ("སྨྲ" . "\x1901cc")
    ("ཁྭ" . "\x19011b")
    ("ཉྭ" . "\x19011e")
    ("ཙྭ" . "\x190121")
    ("ཞྭ" . "\x190123")
    ("ཤྭ" . "\x190127")
    ("ཁྱ" . "\x19013a")
    ("ཕྱ" . "\x19013d")
    ("ཁྲ" . "\x19014a")
    ("ཐྲ" . "\x19014d")
    ("ཕྲ" . "\x190150")
    ("ཤྲ" . "\x190153")
    ("ཛྲ" . "\x190157")
    ("རྔ" . "\x19017a")
    ("རྙ" . "\x19017c")
    ("རྩ" . "\x190182")
    ("རྫ" . "\x190183")
    ("ལྔ" . "\x190199")
    ("སྔ" . "\x1901a9")
    ("སྙ" . "\x1901aa")
    ("སྩ" . "\x1901b1")
    ("ཀྭ" . "\x19011a")
    ("གྭ" . "\x19011c")
    ("ཅྭ" . "\x19011d")
    ("ཏྭ" . "\x19011f")
    ("དྭ" . "\x190120")
    ("ཟྭ" . "\x190124")
    ("རྭ" . "\x190125")
    ("ལྭ" . "\x190126")
    ("སྭ" . "\x190128")
    ("ཧྭ" . "\x190129")
    ("ཀྱ" . "\x190139")
    ("གྱ" . "\x19013b")
    ("པྱ" . "\x19013c")
    ("བྱ" . "\x19013e")
    ("མྱ" . "\x19013f")
    ("ཀྲ" . "\x190149")
    ("གྲ" . "\x19014b")
    ("ཏྲ" . "\x19014c")
    ("དྲ" . "\x19014e")
    ("པྲ" . "\x19014f")
    ("བྲ" . "\x190151")
    ("མྲ" . "\x190152")
    ("སྲ" . "\x190154")
    ("ཧྲ" . "\x190155")
    ("ཇྲ" . "\x190156")
    ("ཀླ" . "\x190159")
    ("གླ" . "\x19015a")
    ("བླ" . "\x19015b")
    ("ཟླ" . "\x19015c")
    ("རླ" . "\x19015d")
    ("སླ" . "\x19015e")
    ("རྐ" . "\x190178")
    ("རྒ" . "\x190179")
    ("རྗ" . "\x19017b")
    ("རྟ" . "\x19017d")
    ("རྡ" . "\x19017e")
    ("རྣ" . "\x19017f")
    ("རྦ" . "\x190180")
    ("རྨ" . "\x190181")
    ("ལྐ" . "\x190197")
    ("ལྒ" . "\x190198")
    ("ལྣ" . "\x190000") ; dummy 0x2121 added 2000/06/08 for transition l -> lng
    ("ལྕ" . "\x19019a")
    ("ལྗ" . "\x19019b")
    ("ལྟ" . "\x19019c")
    ("ལྡ" . "\x19019d")
    ("ལྤ" . "\x19019e")
    ("ལྦ" . "\x19019f")
    ("ལྷ" . "\x1901a0")
    ("སྐ" . "\x1901a7")
    ("སྒ" . "\x1901a8")
    ("སྟ" . "\x1901ab")
    ("སྡ" . "\x1901ac")
    ("སྣ" . "\x1901ad")
    ("སྤ" . "\x1901ae")
    ("སྦ" . "\x1901af")
    ("སྨ" . "\x1901b0")))

)   ; eval-and-compile

(defconst tibetan-regexp
  (eval-when-compile
    (regexp-opt (mapcar #'car
                        (append tibetan-precomposed-transcription-alist
		                tibetan-consonant-transcription-alist
		                tibetan-vowel-transcription-alist
		                tibetan-modifier-transcription-alist
		                tibetan-subjoined-transcription-alist))))
  "Regexp matching a Tibetan transcription of a composable Tibetan sequence.
The result of matching is to be used for indexing alists at conversion
from a roman transcription to the corresponding Tibetan character.")

(defvar tibetan-precomposed-regexp
  (eval-when-compile
    (concat "^"
            (regexp-opt (mapcar #'car tibetan-precomposed-transcription-alist)
                        t)))
  "Regexp string to match a romanized Tibetan complex consonant.
The result of matching is to be used for indexing alists when the input key
from an input method is converted to the corresponding precomposed glyph.")

(defvar tibetan-precomposition-rule-regexp
  (eval-when-compile
    (regexp-opt (mapcar #'car tibetan-precomposition-rule-alist) t))
  "Regexp string to match a sequence of Tibetan consonantic components.
That is, one base consonant and one or more subjoined consonants.
The result of matching is to be used for indexing alist when the component
sequence is converted to the corresponding precomposed glyph.
This also matches some punctuation characters which need conversion.")

(defvar tibetan-decomposed nil)
(defvar tibetan-decomposed-temp nil)

;; For automatic composition.
(set-char-table-range
 composition-function-table '(#xF00 . #xFD1)
 (list (vector tibetan-composable-pattern 0 #'font-shape-gstring)))

(provide 'tibetan)

;;; tibetan.el ends here
