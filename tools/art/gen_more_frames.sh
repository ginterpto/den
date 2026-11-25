#!/bin/zsh
# Second batch: 8 more frames per pet (one Codex call per pet, in parallel), using each pet's idle as reference.
ROOT=$(cd ${0:A:h}/../.. && pwd); source $ROOT/tools/art/pets.zsh
OUT=$ROOT/art_source/pets/raw
MORE=(
  sleep2 "Same character curled up asleep (same pose as a sleeping frame), chest slightly expanded as it breathes in, eyes closed, one small white Z puff just above its head."
  sleep3 "Same character curled up asleep, chest relaxed as it breathes out, eyes closed, a tiny drool-free peaceful smile, two small white Z puffs drifting higher above its head."
  idle3 "Same character standing relaxed, glancing to the side with curious eyes, one ear/antenna/gill slightly tilted."
  thinking2 "Same character thinking: eyes looking up to the other side, one hand/paw tapping its cheek, a small white thought bubble with a tiny yellow lightbulb inside."
  working3 "Same character typing on the same tiny grey laptop, leaning forward with intense focus, tongue slightly out, small sweat drop, third animation frame."
  done2 "Same character celebrating success: jumping with both arms up and a big grin, a small confetti burst of yellow and teal pixels around it."
  attention2 "Same character waving both arms above its head to get attention, mouth open calling out, a bold red exclamation mark above its head."
  background "Same character sitting calmly holding a small steaming mug, watching a tiny floating progress bar half filled in teal, relaxed patient expression."
)
for p in byte mochi bolt; do
  ( $ROOT/tools/art/gen_pet.sh $OUT/$p more-$p "$DESIGN[$p]" $OUT/$p/idle.png $MORE ) &
done; wait
echo ALL-DONE
