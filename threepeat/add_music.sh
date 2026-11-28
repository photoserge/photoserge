#!/usr/bin/env bash
# Adds the anthem from right after "let them fly!" (49.0s), ducks under the scream and the beach lines.
set -euo pipefail
cd "$(dirname "$0")"
IN=${1:-THREEPEAT_picture_v4.mp4}; OUT=${2:-THREEPEAT_v4.mp4}
D=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$IN")
FO=$(python3 -c "print(round($D-1.2,2))")
# volume: dip to 35% under the scream (68.4-72.9s), down to 20% under the beach lines (79.5-89.3s)
VOL="1-0.65*clip((t-68.1)/0.3,0,1)+0.65*clip((t-72.9)/0.4,0,1)-0.8*clip((t-79.0)/0.8,0,1)+0.8*clip((t-89.0)/0.6,0,1)"
ffmpeg -v error -y -i "$IN" -i music/anthem.mp3 -filter_complex "\
[1:a]aresample=48000,aformat=channel_layouts=stereo,asplit=2[m1][m2];\
[m1]atrim=0:40,asetpts=PTS-STARTPTS[p1];[m2]atrim=8:21,asetpts=PTS-STARTPTS[p2];\
[p1][p2]acrossfade=d=1[bed];\
[bed]adelay=49000|49000,apad,atrim=0:$D,volume='$VOL':eval=frame,volume=0.6,afade=t=out:st=$FO:d=1.2[mus];\
[0:a]aresample=48000[orig];[orig][mus]amix=inputs=2:duration=first:normalize=0,loudnorm=I=-16:TP=-1.5[a]" \
-map 0:v -map "[a]" -c:v copy -c:a aac -b:a 192k -movflags +faststart "$OUT"
echo "Done: $OUT"
