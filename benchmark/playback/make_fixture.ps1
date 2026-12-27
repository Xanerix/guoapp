param([string]$OutputDirectory = 'build/video-lab/media')

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
Push-Location -LiteralPath $OutputDirectory
try {
    ffmpeg -nostdin -n -hide_banner -loglevel error `
        -f lavfi -i 'testsrc2=size=1080x1920:rate=30:duration=24' `
        -f lavfi -i 'anullsrc=r=48000:cl=stereo:d=24' -map 0:v -map 1:a `
        -c:v libx264 -preset veryfast -pix_fmt yuv420p -b:v 2600k `
        -minrate 2600k -maxrate 2600k -bufsize 1300k `
        -x264-params 'nal-hrd=cbr:scenecut=0:force-cfr=1' -g 30 -keyint_min 30 -bf 2 `
        -c:a aac -b:a 64k -movflags +faststart -shortest full.mp4
    if ($LASTEXITCODE) { throw '生成测试视频失败' }
    foreach ($entry in @(@(0,6,'a'), @(7,6,'b'), @(14,6,'c'), @(0,3,'short'))) {
        ffmpeg -nostdin -n -hide_banner -loglevel error -ss $entry[0] -i full.mp4 `
            -t $entry[1] -map 0 -c copy -movflags +faststart "$($entry[2]).mp4"
        if ($LASTEXITCODE) { throw '生成短集失败' }
    }
    ffmpeg -nostdin -n -hide_banner -loglevel error -i full.mp4 -t 10 -map 0 -c copy `
        -hls_time 1 -hls_list_size 0 -hls_playlist_type vod -hls_flags independent_segments `
        -hls_segment_filename 'part%d.ts' story.m3u8
    if ($LASTEXITCODE) { throw '生成分段视频失败' }
    ffprobe -v error -of json -show_entries 'stream=codec_name,width,height,duration,r_frame_rate,bit_rate' full.mp4
} finally {
    Pop-Location
}
