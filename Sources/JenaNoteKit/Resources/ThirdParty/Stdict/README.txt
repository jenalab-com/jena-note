JenaNote's Korean proofreading uses word lists derived from the Standard Korean
Language Dictionary (표준국어대사전) of the National Institute of Korean Language
(국립국어원), https://stdict.korean.go.kr

Source data: the dictionary's XML export of 2019-06-25, as archived at
https://github.com/spellcheck-ko/korean-dict-nikl-stdict
(commit 3bac283568a6a2ef5e2645a752fd011de56893a2)

License: Creative Commons Attribution-ShareAlike 2.0 Korea (CC BY-SA 2.0 KR)
https://creativecommons.org/licenses/by-sa/2.0/kr/

What was changed: only headwords were taken. Definitions, pronunciations and
example sentences are not included. The headwords were stripped of their sense
numbers and morpheme marks, sorted, and split into these files:

  Orthography/stdict-words.txt      headwords that are single words
  Orthography/stdict-phrases.txt    headwords that are phrases which may be joined
  Orthography/stdict-loanwords.txt  the words the dictionary marks as loanwords
  Orthography/stdict-adverbs.txt    the words with a sense as an adverb
  Orthography/stdict-redirects.dict nonstandard spellings the dictionary points
                                    to a standard word, selected by rule

These derived files are distributed under the same license, CC BY-SA 2.0 KR.
The rest of JenaNote is not derived from the dictionary and keeps its own license.

Build recipe: Vendor/Stdict/scripts (build-stdict.py, build-redirects.py).
Source manifest: Vendor/Stdict/upstream.json.
