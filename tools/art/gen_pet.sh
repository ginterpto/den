#!/bin/zsh
# Generates pixel-art pet images with ONE Codex CLI call (Codex image tool).
# Usage: tools/art/gen_pet.sh <out-dir> <tag> "<character design>" [ref.png] name1 "subject1" name2 "subject2" ...
# Output: <out-dir>/<name>.png ; logs in <out-dir>/logs/<tag>.{log,out}
OUT=${1:A}; TAG=$2; DESIGN=$3; REF=$4; shift 4
ROOT=$(cd ${0:A:h}/../.. && pwd)
mkdir -p $OUT/logs
LIST=""; i=1; NAMES=()
while (( $# >= 2 )); do
  LIST+="Image $i, saved to $OUT/$1.png: $2
"; NAMES+=($1); i=$((i+1)); shift 2
done
STYLE="Authentic retro pixel art sprite, like a 32x32 pixel game character scaled up with hard nearest-neighbour edges: big square pixels, a limited palette of about 12-16 colours, a dark 1-pixel outline, simple 2-tone shading, no anti-aliasing, no blur, no gradients. Cute chibi proportions (big head, tiny body), friendly big eyes. The single character is centred, full body visible, filling about 70% of the frame, facing the viewer (3/4 front). Background: one perfectly flat solid pure magenta colour #FF00FF filling the whole image, no floor, no shadow, no scenery. Never use magenta or pink-purple close to #FF00FF on the character itself. No text, no letters, no numbers, no logos, no UI, no border, no watermark."
P="Use your image generation tool to create $((i-1)) separate square images (1:1), one per item below.

CHARACTER DESIGN (keep it IDENTICAL in every image: same colours, same proportions, same accessories; only the pose/expression changes): $DESIGN

ART DIRECTION for every image: $STYLE

$LIST
Generate them one at a time, copy each generated PNG to the exact path given for it, and finally list every saved path."
IMGS=(); [ "$REF" != "-" ] && IMGS=(-i $REF)
cd $ROOT && codex exec --skip-git-repo-check -s workspace-write -C $ROOT $IMGS -o $OUT/logs/$TAG.log "$P" > $OUT/logs/$TAG.out 2>&1 < /dev/null
for n in $NAMES; do [ -f $OUT/$n.png ] && echo "OK $n" || echo "FAIL $n"; done
