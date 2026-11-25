#!/bin/zsh
# Step 1: one base idle image per pet (one Codex call). Step 2: per pet, 9 poses using its base as reference (parallel).
ROOT=$(cd ${0:A:h}/../.. && pwd); source $ROOT/tools/art/pets.zsh
OUT=$ROOT/art_source/pets/raw
if [ ! -f $OUT/byte/idle.png ] || [ ! -f $OUT/mochi/idle.png ] || [ ! -f $OUT/bolt/idle.png ]; then
  for p in byte mochi bolt; do
    [ -f $OUT/$p/idle.png ] || $ROOT/tools/art/gen_pet.sh $OUT/$p base-$p "$DESIGN[$p]" - idle "The character standing in a friendly idle pose, smiling, looking at the viewer." &
  done; wait
fi
for p in byte mochi bolt; do
  ( $ROOT/tools/art/gen_pet.sh $OUT/$p poses-$p "$DESIGN[$p]" $OUT/$p/idle.png $POSES ) &
done; wait
echo ALL-DONE
