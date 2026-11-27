#!/usr/bin/env bash
# Rough cut: joins the 16 clips with the in-and-out points from the script.
# Keeps each clip's own generated sound. Add the music on top in your editor.
set -euo pipefail
cd "$(dirname "$0")/clips"

# clip:start:duration (seconds)
EDL="01:0:5 02:0:4 03:0:5 04:0:4 05:0:5 06:0:4.5 07:0:10 08:0:5 09:0:10 10:0:5 11:0:2.6 12:0:5 13:0:5 14:0:10 15:0:5 16:0:5"

inputs=(); filters=""; concat=""; i=0
for e in $EDL; do
  IFS=: read -r n ss dur <<<"$e"
  inputs+=(-ss "$ss" -t "$dur" -i "clip$n.mp4")
  filters+="[$i:v]scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2,fps=24,format=yuv420p,setsar=1[v$i];"
  filters+="[$i:a]aresample=48000,aformat=channel_layouts=stereo[a$i];"
  concat+="[v$i][a$i]"; i=$((i+1))
done
filters+="${concat}concat=n=$i:v=1:a=1[vc][ac];"
filters+="[vc]fade=t=in:st=0:d=0.8[v];[ac]afade=t=in:st=0:d=0.8,loudnorm=I=-16:TP=-1.5[a]"

ffmpeg -v error -y "${inputs[@]}" -filter_complex "$filters" -map "[v]" -map "[a]" \
  -c:v libx264 -crf 20 -preset medium -c:a aac -b:a 192k -movflags +faststart ../THREEPEAT_roughcut.mp4
# fade out the last second
d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 ../THREEPEAT_roughcut.mp4)
st=$(python3 -c "print(round($d-1.2,2))")
ffmpeg -v error -y -i ../THREEPEAT_roughcut.mp4 -vf "fade=t=out:st=$st:d=1.2" -af "afade=t=out:st=$st:d=1.2" \
  -c:v libx264 -crf 20 -c:a aac -b:a 192k -movflags +faststart ../THREEPEAT_roughcut_final.mp4
mv ../THREEPEAT_roughcut_final.mp4 ../THREEPEAT_roughcut.mp4
echo "Done: $(ffprobe -v error -show_entries format=duration -of csv=p=0 ../THREEPEAT_roughcut.mp4) seconds"
