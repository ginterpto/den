#!/bin/zsh
# Grab batch: 3 "being picked up" frames per pet (parallel Codex calls), each pet's idle as reference.
ROOT=$(cd ${0:A:h}/../.. && pwd); source $ROOT/tools/art/pets.zsh
OUT=$ROOT/art_source/pets/raw
typeset -A HOLD
HOLD[byte]="held up by the scruff of its neck"
HOLD[mochi]="held up by the top of its head"
HOLD[bolt]="held up by the tip of its antenna"
for p in byte mochi bolt; do
  GRAB=(
    grab "Same character $HOLD[$p] by an unseen hand (do NOT draw the hand), dangling in mid-air with its body hanging straight down, arms and legs dangling limp, big surprised round eyes, small open 'o' mouth, two tiny motion lines beside it. The grab point is at the very top centre of the character."
    grab2 "Same character $HOLD[$p] by an unseen hand (do NOT draw the hand), dangling in mid-air and flailing comically: legs kicking, arms waving, wobbly worried-but-cute expression, a tiny sweat drop. The grab point is at the very top centre of the character."
    grab3 "Same character $HOLD[$p] by an unseen hand (do NOT draw the hand), dangling in mid-air and loving the ride: arms spread out like flying, legs swinging, eyes squeezed shut with a huge happy grin, a couple of tiny sparkles. The grab point is at the very top centre of the character."
  )
  ( $ROOT/tools/art/gen_pet.sh $OUT/$p grab-$p "$DESIGN[$p]" $OUT/$p/idle.png $GRAB ) &
done; wait
echo ALL-DONE
