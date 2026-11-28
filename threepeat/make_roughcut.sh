#!/usr/bin/env bash
# Rough cut v4: joins the clips with the in-and-out points below.
# Keeps each clip's own generated sound. Add the music on top in your editor.
set -euo pipefail
cd "$(dirname "$0")/clips"

# file:start:duration (seconds)
EDL="clip01.mp4:0:5
clip02.mp4:0:4
clip03_text.mp4:0:5
clip04.mp4:0:4
clip05.mp4:0:5
clip06.mp4:0:4.5
clip07.mp4:0:10
v2/clip08_fx.mp4:0:5
v3/clip09_b.mp4:0:7
v2/clip10.mp4:0:5
v2/clip11.mp4:0:5
v3/clip20a.mp4:0:5
v3/clip20b_slow.mp4:0:3.88
v3/clip20c.mp4:0:4.5
v3/clip20d_slow.mp4:0:6.56
clip14.mp4:0:10
clip15.mp4:0:5
v2/clip16.mp4:0:5"

inputs=(); filters=""; concat=""; i=0
while IFS=: read -r f ss dur; do
  inputs+=(-ss "$ss" -t "$dur" -i "$f")
  filters+="[$i:v]scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2,fps=24,format=yuv420p,setsar=1[v$i];"
  filters+="[$i:a]aresample=48000,aformat=channel_layouts=stereo[a$i];"
  concat+="[v$i][a$i]"; i=$((i+1))
done <<<"$EDL"
filters+="${concat}concat=n=$i:v=1:a=1[vc][ac];"
filters+="[vc]fade=t=in:st=0:d=0.8[v];[ac]afade=t=in:st=0:d=0.8,loudnorm=I=-16:TP=-1.5[a]"

ffmpeg -v error -y "${inputs[@]}" -filter_complex "$filters" -map "[v]" -map "[a]" \
  -c:v libx264 -crf 20 -preset medium -c:a aac -b:a 192k -movflags +faststart ../tmp_cut.mp4
d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 ../tmp_cut.mp4)
st=$(python3 -c "print(round($d-1.2,2))")
ffmpeg -v error -y -i ../tmp_cut.mp4 -vf "fade=t=out:st=$st:d=1.2" -af "afade=t=out:st=$st:d=1.2" \
  -c:v libx264 -crf 20 -c:a aac -b:a 192k -movflags +faststart ../THREEPEAT_picture_v4.mp4
rm ../tmp_cut.mp4
echo "Done: $(ffprobe -v error -show_entries format=duration -of csv=p=0 ../THREEPEAT_picture_v4.mp4) seconds"
