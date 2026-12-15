#!/usr/bin/env bash
# Automated check on a throwaway debug copy (build/check/Cadence.app, demo library):
# builds it, plays music, rebuilds it in place, confirms "Update ready", restarts
# it, confirms the new process resumed the same song from the same place, then
# quits and reopens it and confirms the song is back, paused.
# Never touches the user's own app. Screenshots land in build/check/out/.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/check/Cadence.app
# Its own bundle ID, so its settings, saved state and permissions stay apart
# from the user's app.
export BUNDLE_ID=com.owenconti.cadence.check
OUT="$PWD/build/check/out"
post() { notifyutil -p "com.owenconti.cadence.check.$1"; }
# Writes a fresh state.json: numbered, so a late snapshot can't pass for this one.
snapshot() {
    local id="$RANDOM$RANDOM$RANDOM"; echo "$id" > "$OUT/snapshot.txt"
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        post snapshot; sleep 0.3
        [[ "$(python3 -c "import json; print(json.load(open('$OUT/state.json')).get('snapshot'))" 2>/dev/null)" == "$id" ]] && return 0
    done
    return 1
}
# Reading state that isn't fresh would test the wrong thing: stop the check.
state() {
    snapshot || { echo "FAIL: the app didn't answer for its state" >&2; pkill -f "$APP/Contents/MacOS/Cadence"; kill "$$"; exit 1; }
    python3 -c "import json,sys; print(json.load(open('$OUT/state.json'))['$1'])"; }
# Posts a hook until a state key has the value (notifications can be dropped).
until_state() { for _ in 1 2 3; do post "$1"; sleep 0.6; [[ "$(state "$2")" == "$3" ]] && return 0; done; return 1; }
# Presses a key once (see CheckHooks `press`), resending until the app says it ran.
presses=0
press() {
    presses=$((presses + 1)); echo "$presses $1" > "$OUT/press.txt"
    for _ in 1 2 3 4 5; do post press; sleep 0.4; [[ "$(state pressed)" == "$presses" ]] && return 0; done
    return 1
}
# Runs steps inside the app, in order (see CheckHooks `run`), and waits for them.
steps() {
    local id="$RANDOM$RANDOM$RANDOM"
    { echo "$id"; printf '%s\n' "$@"; } > "$OUT/run.txt"
    for _ in $(seq 1 40); do post run; sleep 0.5; [[ "$(state ran)" == "$id" ]] && return 0; done
    return 1
}
# Cadence's queue and the engine's must match: same songs, same order.
in_step() {
    [[ "$(state queueIDs)" == "$(state engineQueueIDs)" ]] || fail "$1: Cadence's queue and the player's differ"
}
fail() { echo "FAIL: $*" >&2; pkill -f "$APP/Contents/MacOS/Cadence" || true; exit 1; }

pkill -f "$APP/Contents/MacOS/Cadence" || true
rm -rf "$OUT"
CONFIG=debug APP="$APP" scripts/bundle.sh >/dev/null
open -g -n --env CADENCE_CHECK_DIR="$OUT" "$APP"
sleep 4
# The repeat mode is kept across launches: start from off, whatever an
# earlier (failed) check left.
steps "repeat off" || fail "steps didn't run"

post play; sleep 3
pid=$(state pid); track=$(state track); position=$(state position); source=$(state source)
[[ "$source" == Playlist:* ]] || fail "no 'playing from' source: $source"
[[ "$(state playing)" == True ]] || fail "music didn't start"
cp "$OUT/window.png" "$OUT/1-playing.png"
echo "ok   playing '$track' at ${position%.*}s (pid $pid), from $source"

CONFIG=debug APP="$APP" scripts/bundle.sh >/dev/null
sleep 4
[[ "$(state updateReady)" == True ]] || fail "rebuild wasn't noticed"
cp "$OUT/window.png" "$OUT/2-update-ready.png"
echo "ok   update ready after rebuild"

until_state select-artists section artists || fail "couldn't go to Artists"
queue=$(state queueIDs); index=$(state index); position=$(state position); restarted_at=$(date +%s)
post restart; sleep 7
[[ "$(state pid)" != "$pid" ]] || fail "app didn't restart"
[[ "$(state track)" == "$track" ]] || fail "resumed a different song: $(state track)"
[[ "$(state queueIDs)" == "$queue" ]] || fail "the queue changed across the restart"
[[ "$(state index)" == "$index" ]] || fail "resumed at queue position $(state index) instead of $index"
[[ "$(state section)" == artists ]] || fail "came back to $(state section) instead of Artists"
[[ "$(state playing)" == True ]] || fail "music didn't resume"
after=$(state position); elapsed=$(( $(date +%s) - restarted_at ))
python3 -c "import sys; sys.exit(0 if $position <= $after <= $position + $elapsed + 3 else 1)" \
    || fail "resumed at ${after}s; expected ${position}s plus the ${elapsed}s the restart took"
[[ "$(state updateReady)" == False ]] || fail "new copy still says update ready"
[[ "$(state source)" == "$source" ]] || fail "lost where it was playing from: $(state source)"
cp "$OUT/window.png" "$OUT/3-restarted.png"
echo "ok   restarted (pid $(state pid)); '$track' resumed at ${after%.*}s"

inorder=$(state upNextAll)
post shuffle; sleep 1
[[ "$(state shuffled)" == True ]] || fail "shuffle didn't turn on"
[[ "$(state track)" == "$track" ]] || fail "turning shuffle on changed the current song"
[[ "$(state upNextAll)" != "$inorder" ]] || fail "shuffle didn't change what's up next"
cp "$OUT/window.png" "$OUT/4-shuffled.png"
echo "ok   shuffle on; '$track' still playing"

queue=$(state queueIDs); index=$(state index); quit_position=$(state position); pid=$(state pid)
post quit; sleep 2
pgrep -f "$APP/Contents/MacOS/Cadence" >/dev/null && fail "app didn't quit"
open -g -n --env CADENCE_CHECK_DIR="$OUT" "$APP"; sleep 5
[[ "$(state pid)" != "$pid" ]] || fail "still talking to the copy that was asked to quit"
[[ "$(state track)" == "$track" ]] || fail "after quitting and reopening, got '$(state track)' instead of '$track'"
[[ "$(state playing)" == False ]] || fail "reopened app started playing by itself"
[[ "$(state queueIDs)" == "$queue" && "$(state index)" == "$index" ]] || fail "the queue or its position changed across quitting"
reopened=$(state position)
python3 -c "import sys; sys.exit(0 if abs($reopened - $quit_position) <= 3 else 1)" || fail "reopened at ${reopened}s instead of about ${quit_position}s"
[[ "$(state shuffled)" == True ]] || fail "shuffle wasn't remembered"
[[ "$(state source)" == "$source" ]] || fail "lost where it was playing from after reopening: $(state source)"
cp "$OUT/window.png" "$OUT/5-reopened.png"
echo "ok   quit and reopened; '$track' is back, paused at $(state position | cut -d. -f1)s, still shuffled"

post open-album; sleep 1.5
[[ "$(state page)" == album ]] || fail "clicking the album didn't open it: $(state page)"
echo "ok   opened the album '$(state pageTitle)' from Now Playing"

post shuffle; sleep 1
[[ "$(state shuffled)" == False ]] || fail "shuffle didn't turn off"
[[ "$(state track)" == "$track" ]] || fail "turning shuffle off changed the current song"
[[ "$(state upNextAll)" == "$inorder" ]] || fail "turning shuffle off didn't restore the order"
echo "ok   shuffle off; the original order is back"

snapshot || fail "the app didn't answer for its state"
python3 - "$OUT/state.json" <<'PY' || fail "playlist sorting is wrong"
import json, sys
s = json.load(open(sys.argv[1]))
names, sizes = s["playlistsName"], [int(x.rsplit(":", 1)[1]) for x in s["playlistsSize"]]
assert names == sorted(names, key=str.casefold), ("A–Z", names)
assert sizes == sorted(sizes, reverse=True) and min(sizes) >= 0, ("Largest", s["playlistsSize"])
PY
post play-last-playlist; sleep 1.5
last=$(state source | sed 's/^Playlist: //')
recent=$(python3 -c "import json; print(json.load(open('$OUT/state.json'))['playlistsRecent'][0])")
[[ "$recent" == "$last" ]] || fail "Recent doesn't put the playlist just played ('$last') first: '$recent'"
echo "ok   playlists sort A–Z, by size, and by recent ('$last' first after playing it)"
[[ "$(state mosaics)" -ge 1 ]] || fail "no playlist got a cover made of its songs' covers"
echo "ok   playlists get covers made of their songs' covers ($(state mosaics))"

post focus-filter; sleep 1
press cmd-k && [[ "$(state paletteOpen)" == True ]] || fail "⌘K didn't open the palette"
post type-glass; sleep 0.6
[[ "$(state paletteQuery)" == glass && -z "$(state filterText)" ]] || fail "typing after opening ⌘K didn't reach its search field (query '$(state paletteQuery)', page filter '$(state filterText)')"
press esc && [[ "$(state paletteOpen)" == False ]] || fail "Esc didn't close ⌘K"
echo "ok   ⌘K opens with its search field focused: typing lands in it, even from a filter field; Esc closes it"

press cmd-b && [[ "$(state sidebarHidden)" == True ]] || fail "⌘B didn't hide the sidebar"
cp "$OUT/window.png" "$OUT/6-sidebar-hidden.png"
press cmd-b && [[ "$(state sidebarHidden)" == False ]] || fail "⌘B didn't bring the sidebar back"
echo "ok   ⌘B hides and shows the sidebar"

press shift-cmd-f && [[ "$(state nowPlayingMode)" == True ]] || fail "⇧⌘F didn't open Now Playing"
cp "$OUT/window.png" "$OUT/7-now-playing.png"
press esc && [[ "$(state nowPlayingMode)" == False ]] || fail "Esc didn't leave Now Playing"
press shift-cmd-f && [[ "$(state nowPlayingMode)" == True ]] || fail "⇧⌘F didn't open Now Playing again"
press shift-cmd-f && [[ "$(state nowPlayingMode)" == False ]] || fail "⇧⌘F didn't leave Now Playing"
echo "ok   ⇧⌘F opens and leaves Now Playing, as does Esc"

# The same song twice in the queue: quitting and reopening comes back to the
# copy that was playing, not the first.
until_state play-duplicates index 2 || fail "couldn't play a queue with a song in it twice"
sleep 2.5
pid=$(state pid)
post quit; sleep 2
pgrep -f "$APP/Contents/MacOS/Cadence" >/dev/null && fail "app didn't quit"
open -g -n --env CADENCE_CHECK_DIR="$OUT" "$APP"; sleep 5
[[ "$(state pid)" != "$pid" ]] || fail "still talking to the copy that was asked to quit"
[[ "$(state index)" == 2 ]] || fail "reopened at queue position $(state index) instead of 2, the second copy of the song"
echo "ok   a song queued twice comes back as the copy that was playing"

until_state play-duplicates-first index 0 || fail "couldn't play a queue with a song in it twice, from the first copy"
inorder=$(state upNextAll)
press cmd-s && [[ "$(state shuffled)" == True ]] || fail "⌘S didn't turn shuffle on"
press cmd-s && [[ "$(state shuffled)" == False ]] || fail "⌘S didn't turn shuffle off"
[[ "$(state upNextAll)" == "$inorder" ]] || fail "shuffle on then off changed the order of a queue with a song in it twice"
echo "ok   ⌘S on and off puts a queue with a song in it twice back in order"

# Shuffled: songs added to the queue play before the rest (each after those
# added before it), stay next when another song is picked, through shuffle
# off and on, and across quitting.
steps "play-playlist 0 shuffled" "wait 1" "add-to-queue 1 0" "wait 0.3" "add-to-queue 1 -1" "wait 0.3" || fail "steps didn't run"
queued=$(state queuedIDs)
[[ "$queued" == *,* ]] || fail "shuffled, two songs added to the queue weren't both queued: '$queued'"
[[ "$(state upNextAll)" == "$queued"* ]] || fail "shuffled, songs added to the queue aren't next: up next is $(state upNextAll), queued $queued"
in_step "adding to a shuffled queue"
steps "pick 0 3" "wait 1" || fail "steps didn't run"
[[ "$(state queuedIDs)" == "$queued" && "$(state upNextAll)" == "$queued"* ]] || fail "picking another song while shuffled lost the queued songs: $(state upNextAll)"
in_step "picking a song while shuffled"
press cmd-s && [[ "$(state shuffled)" == False ]] || fail "⌘S didn't turn shuffle off"
[[ "$(state upNextAll)" == "$queued"* ]] || fail "turning shuffle off moved the queued songs: $(state upNextAll)"
press cmd-s && [[ "$(state shuffled)" == True ]] || fail "⌘S didn't turn shuffle back on"
[[ "$(state upNextAll)" == "$queued"* ]] || fail "turning shuffle on moved the queued songs: $(state upNextAll)"
in_step "shuffle off and on with queued songs"
pid=$(state pid)
post quit; sleep 2
open -g -n --env CADENCE_CHECK_DIR="$OUT" "$APP"; sleep 5
[[ "$(state pid)" != "$pid" ]] || fail "still talking to the copy that was asked to quit"
[[ "$(state queuedIDs)" == "$queued" ]] || fail "quitting forgot the queued songs: '$(state queuedIDs)' instead of '$queued'"
echo "ok   shuffled, songs added to the queue play next, through picking another song, shuffle off and on, and quitting"

# Up Next can be reordered and pruned: shuffled (the songs you queued) and not
# (everything after the current song), the player's queue following along.
first=${queued%%,*}; second=${queued#*,}
steps "move-up-next 1 0" "wait 0.3" || fail "steps didn't run"
[[ "$(state queuedIDs)" == "$second,$first" ]] || fail "moving the second queued song up gave '$(state queuedIDs)', not '$second,$first'"
in_step "moving a queued song"
steps "remove-up-next 0" "wait 0.3" || fail "steps didn't run"
[[ "$(state queuedIDs)" == "$first" && "$(state upNextAll)" == "$first"* ]] || fail "removing a queued song left '$(state queuedIDs)'"
in_step "removing a queued song"
steps "play-playlist 0" "wait 1" || fail "steps didn't run"
before=$(state upNextAll)
expected=$(python3 -c "ids='$before'.split(','); ids.pop(0); ids.insert(0, ids.pop(2)); print(','.join(ids))")
steps "remove-up-next 0" "wait 0.3" "move-up-next 2 0" "wait 0.3" || fail "steps didn't run"
[[ "$(state upNextAll)" == "$expected" ]] || fail "removing and moving songs in Up Next gave $(state upNextAll), not $expected"
in_step "editing Up Next in order"
echo "ok   Up Next songs can be moved and removed, shuffled or not, and the player follows"

# Every visible Up Next row in All Songs has an index past the end of
# the four-song queue that replaces it. Let the list draw both queues.
steps "pick -1 20" "wait 0.6" || fail "couldn't pick a song in All Songs"
[[ "$(state index)" == 20 && -n "$(state upNextAll)" ]] || fail "didn't populate Up Next in All Songs"
steps "play-duplicates 2" "wait 0.6" || fail "couldn't replace the long queue"
[[ "$(state queue)" == 4 && "$(state index)" == 2 && "$(state enginePlaying)" == True ]] || fail "shorter queue didn't start playing"
in_step "replacing a long queue"
echo "ok   picking a song in a shorter queue keeps Up Next and playback working"

# The player's timing paths, with the simulated engine slowed down or
# refusing, as Apple Music can be.
steps "sim prepare=2" "play-playlist 0" "toggle" "wait 3" "sim prepare=0" || fail "steps didn't run"
[[ "$(state playingNow)" == False && "$(state enginePlaying)" == False ]] || fail "a pause while the queue was still starting didn't hold"
in_step "pause while starting"
echo "ok   a pause while a slow queue is still starting holds"

steps "sim prepare=2" "toggle" "play-playlist 1" "wait 3" "sim prepare=0" || fail "steps didn't run"
[[ "$(state playingNow)" == True && "$(state enginePlaying)" == True ]] || fail "a queue that took a while to start never started playing"
in_step "slow start"
echo "ok   a queue that takes a while to start still plays"

steps "sim insert=2" "play-playlist 0" "wait 0.5" "add-to-queue 1 -1" "wait 0.3" "play-playlist 2" "wait 3" "sim insert=0" || fail "steps didn't run"
in_step "adding a song while another queue started"
echo "ok   adding a song while a new queue starts leaves the two queues matching"

queue=$(state queueIDs)
steps "sim refuse=1" "add-to-queue 1 -1" "wait 0.5" "sim refuse=0" || fail "steps didn't run"
[[ "$(state queueIDs)" == "$queue" ]] || fail "a song the player refused still went into the queue"
[[ "$(state notice)" == Couldn* ]] || fail "a refused song didn't say so: '$(state notice)'"
in_step "refused song"
echo "ok   a song the player refuses stays out of the queue, and the Now panel says why"

steps "sim play=1.5" "toggle" "toggle" "toggle" "wait 2.5" "sim play=0" || fail "steps didn't run"
[[ "$(state playingNow)" == False && "$(state enginePlaying)" == False ]] || fail "a slow play queued before a pause won over it"
echo "ok   a pause given after a slow play still wins"

steps "toggle" "sim insert=6" "add-to-queue 1 0" "wait 0.3" || fail "steps didn't run"
t1=$(state engineTime); p1=$(state position); sleep 1.5; p2=$(state position)
python3 -c "import sys; sys.exit(0 if $p2 - $p1 >= 1 else 1)" || fail "the position stood still while a song was being added ($p1 → $p2)"
steps "wait 5" "sim insert=0" || fail "steps didn't run"
in_step "slow add"
echo "ok   the position keeps moving while a slow add is under way"

# Apple Music can refuse to start partway through a queue ("unexpected start
# item"); Cadence then starts at that song without the ones before it.
steps "sim refusestart=1" "play-duplicates 2" "wait 1" "sim refusestart=0" || fail "steps didn't run"
[[ "$(state index)" == 0 && "$(state queue)" == 2 ]] || fail "a refused start didn't start at the song without those before it: index $(state index) of $(state queue)"
[[ "$(state playingNow)" == True && "$(state enginePlaying)" == True ]] || fail "after a refused start, nothing played"
[[ "$(state notice)" == "" ]] || fail "a refused start that was recovered from still showed '$(state notice)'"
in_step "refused start"
echo "ok   when the player won't start partway through a queue, it starts at that song without the ones before it"

until_state play-duplicates index 2 || fail "couldn't play a queue with a song in it twice"
sleep 1
[[ "$(state engineIndex)" == 2 ]] || fail "the player started at its entry $(state engineIndex), not the second copy (2)"
in_step "song queued twice"
echo "ok   the player starts at the very copy of a song queued twice"

# Shuffled, from the second copy; restart; shuffle off: the copies must
# come back in their own order.
steps "play-duplicates 2 shuffled" "wait 0.5" || fail "steps didn't run"
expected=$(python3 -c "ids='$(state unshuffledIDs)'.split(','); del ids[2]; print(','.join(ids))")
pid=$(state pid)
post quit; sleep 2
open -g -n --env CADENCE_CHECK_DIR="$OUT" "$APP"; sleep 5
[[ "$(state pid)" != "$pid" ]] || fail "still talking to the copy that was asked to quit"
press cmd-s && [[ "$(state shuffled)" == False ]] || fail "⌘S didn't turn shuffle off after reopening"
[[ "$(state upNextAll)" == "$expected" ]] || fail "after reopening, shuffle off put a song queued twice out of order: $(state upNextAll) instead of $expected"
echo "ok   shuffled with a song queued twice, reopened, shuffle off: back in order"

# Repeat modes, through the simulated engine. A song is run to its end by
# seeking to 1.5 s before it. Cadence's queue and the player's must match
# after each.
ids() { state "$1" | tr ',' '\n'; }
steps "repeat one" "play-playlist 0" "wait 1" "seek -1.5" "wait 2.5" || fail "steps didn't run"
[[ "$(state index)" == 0 && "$(state engineIndex)" == 0 ]] || fail "repeat one: the song didn't play again (at $(state index), the player at $(state engineIndex))"
[[ "$(state playingNow)" == True && "$(state enginePlaying)" == True ]] || fail "repeat one: playback stopped at the song's end"
python3 -c "import sys; sys.exit(0 if $(state position) < 10 else 1)" || fail "repeat one: the song didn't start over ($(state position)s in)"
in_step "repeat one at a song's end"
steps "next" "wait 0.6" || fail "steps didn't run"
[[ "$(state index)" == 1 && "$(state engineIndex)" == 1 ]] || fail "repeat one: Next didn't move on (at $(state index), the player at $(state engineIndex))"
[[ "$(state repeat)" == one ]] || fail "Next turned repeat one off: $(state repeat)"
in_step "next under repeat one"
upnext=$(ids upNextAll | head -1)
steps "play-next 1 0" "wait 0.5" "seek -1.5" "wait 2.5" || fail "steps didn't run"
queued=$(ids queuedIDs | head -1)
[[ "$(state index)" == 1 && -n "$queued" && "$(ids upNextAll | head -1)" == "$queued" ]] || fail "repeat one with a song queued: didn't replay the current song, or lost the queued one (at $(state index), up next $(state upNextAll))"
steps "next" "wait 0.6" || fail "steps didn't run"
[[ "$(state trackID)" == "$queued" && "$(ids upNextAll | head -1)" == "$upnext" ]] || fail "repeat one: Next didn't play the song queued with Play Next ($(state trackID), not $queued)"
in_step "play next under repeat one"
echo "ok   repeat one plays the song again when it ends; Next moves on (to a Play Next song first) and repeat stays on"

steps "repeat all" "play-playlist 0" "wait 0.6" || fail "steps didn't run"
first=$(ids queueIDs | head -1); last=$(ids queueIDs | tail -1); count=$(state queue)
steps "jump -1" "wait 0.6" "seek -1.5" "wait 2.5" || fail "steps didn't run"
[[ "$(state index)" == 0 && "$(state engineIndex)" == 0 && "$(state trackID)" == "$first" ]] || fail "repeat all: the end of the queue didn't go back to its first song (at $(state index), the player at $(state engineIndex))"
[[ "$(state playingNow)" == True && "$(state enginePlaying)" == True && "$(state queue)" == "$count" ]] || fail "repeat all: playback stopped, or the queue changed, at the end"
in_step "repeat all at the end of the queue"
steps "jump -1" "wait 0.6" "next" "wait 1" || fail "steps didn't run"
[[ "$(state index)" == 0 && "$(state trackID)" == "$first" && "$(state enginePlaying)" == True ]] || fail "repeat all: Next on the last song didn't go back to the first (at $(state index))"
in_step "next past the end under repeat all"
steps "jump -2" "wait 0.6" "add-to-queue 1 0" "wait 0.5" || fail "steps didn't run"
queued=$(state queuedIDs)
[[ "$(state upNextAll)" == "$last,$queued" ]] || fail "repeat all: a song added to the queue isn't after the last: $(state upNextAll)"
steps "seek -1.5" "wait 2.2" || fail "steps didn't run"
[[ "$(state trackID)" == "$last" ]] || fail "repeat all: the last song didn't play before the queued one"
steps "seek -1.5" "wait 2.2" || fail "steps didn't run"
[[ "$(state trackID)" == "$queued" ]] || fail "repeat all: the song added to the queue didn't play after the last ($(state trackID))"
steps "seek -1.5" "wait 2.2" || fail "steps didn't run"
[[ "$(state index)" == 0 && "$(state trackID)" == "$first" && -z "$(state queuedIDs)" ]] || fail "repeat all: after the queued song, didn't start over (at $(state index), still queued '$(state queuedIDs)')"
in_step "repeat all with a song added to the queue"
steps "play-playlist 0 shuffled" "wait 0.6" || fail "steps didn't run"
order=$(state queueIDs)
steps "jump -1" "wait 0.6" "seek -1.5" "wait 2.5" || fail "steps didn't run"
[[ "$(state index)" == 0 && "$(state queueIDs)" == "$order" && "$(state enginePlaying)" == True ]] || fail "repeat all, shuffled: didn't start the same shuffled order over (at $(state index))"
in_step "repeat all while shuffled"
echo "ok   repeat all goes back to the first song at the end and on Next, after queued songs, shuffled in the same order"

steps "repeat off" "play-playlist 0" "wait 0.6" "jump -1" "wait 0.6" "seek -1.5" "wait 2.5" || fail "steps didn't run"
[[ "$(state playingNow)" == False && "$(state enginePlaying)" == False ]] || fail "repeat off: playback carried on past the last song"
in_step "repeat off at the end"
echo "ok   repeat off stops after the last song"

press cmd-r && [[ "$(state repeat)" == all ]] || fail "⌘R didn't turn on repeat all: $(state repeat)"
press cmd-r && [[ "$(state repeat)" == one ]] || fail "⌘R didn't go on to repeat one: $(state repeat)"
pid=$(state pid)
post quit; sleep 2
open -g -n --env CADENCE_CHECK_DIR="$OUT" "$APP"; sleep 5
[[ "$(state pid)" != "$pid" ]] || fail "still talking to the copy that was asked to quit"
[[ "$(state repeat)" == one ]] || fail "repeat one wasn't remembered after quitting: $(state repeat)"
press cmd-r && [[ "$(state repeat)" == off ]] || fail "⌘R didn't turn repeat off: $(state repeat)"
echo "ok   ⌘R steps off → all → one → off, and the mode is remembered after quitting"

# Tempo: each song's is measured once, and a speed chosen for a song is kept
# for it, across other songs and quitting.
steps "play-playlist 0" "wait 1.5" || fail "steps didn't run"
song=$(state trackID); bpm=$(state tempoBPM)
python3 -c "import sys; sys.exit(0 if 60 <= $bpm <= 200 else 1)" || fail "the song's tempo wasn't measured: $bpm"
steps "tempo reset" "tempo 6" "wait 0.6" || fail "steps didn't run"
rate=$(state tempoRate)
python3 -c "import sys; sys.exit(0 if abs($rate - (round($bpm) + 6) / $bpm) < 0.001 else 1)" || fail "6 BPM faster gave a speed of $rate for a $bpm BPM song"
python3 -c "import sys; sys.exit(0 if abs($(state engineRate) - $rate) < 0.001 else 1)" || fail "the player didn't take the song's new speed ($(state engineRate), not $rate)"
timed() { snapshot && python3 -c "import json; s=json.load(open('$OUT/state.json')); print(s['engineTime'], s['clock'])"; }
read -r p1 c1 < <(timed); sleep 2; read -r p2 c2 < <(timed)
python3 -c "import sys; sys.exit(0 if abs(($p2 - $p1) / ($c2 - $c1) - $rate) < 0.05 else 1)" || fail "at speed $rate the song moved $p1 → $p2 while the clock moved $c1 → $c2"
steps "play-playlist 2" "wait 1" || fail "steps didn't run"
[[ "$(state trackID)" != "$song" ]] || fail "playlist 2 starts with the same song"
python3 -c "import sys; sys.exit(0 if abs($(state engineRate) - 1) < 0.001 else 1)" || fail "another song took the first one's speed: $(state engineRate)"
steps "play-playlist 0" "wait 1" || fail "steps didn't run"
python3 -c "import sys; sys.exit(0 if abs($(state engineRate) - $rate) < 0.001 else 1)" || fail "playing the song again didn't bring back its speed: $(state engineRate)"
pid=$(state pid)
post quit; sleep 2
open -g -n --env CADENCE_CHECK_DIR="$OUT" "$APP"; sleep 5
[[ "$(state pid)" != "$pid" && "$(state trackID)" == "$song" ]] || fail "didn't reopen on the same song"
steps "toggle" "wait 1" || fail "steps didn't run"
python3 -c "import sys; sys.exit(0 if abs($(state engineRate) - $rate) < 0.001 and $(state tempoBPM) == $bpm else 1)" \
    || fail "after quitting, the song played at $(state engineRate) (wanted $rate), tempo $(state tempoBPM)"
steps "tempo reset" "wait 0.6" || fail "steps didn't run"
python3 -c "import sys; sys.exit(0 if abs($(state engineRate) - 1) < 0.001 else 1)" || fail "Original tempo left the song at $(state engineRate)"
in_step "tempo"
echo "ok   a song's tempo is measured ($bpm BPM); +6 BPM plays it at ${rate:0:5}×, only that song, and still after quitting; reset puts it back"

# ⌘W closes the window but the app keeps running, and playing; ⌘0 and
# reopening the app (as a Dock click does) bring the window back.
steps "play-playlist 0" "wait 1" || fail "steps didn't run"
pid=$(state pid)
press cmd-w && [[ "$(state windowOpen)" == False ]] || fail "⌘W didn't close the window"
[[ "$(state pid)" == "$pid" ]] || fail "closing the window quit the app"
p1=$(state position); sleep 2
[[ "$(state playingNow)" == True && "$(state enginePlaying)" == True ]] || fail "the music stopped when the window closed"
python3 -c "import sys; sys.exit(0 if $(state position) > $p1 + 1 else 1)" || fail "the music didn't carry on with the window closed"
press cmd-0 && [[ "$(state windowOpen)" == True ]] || fail "⌘0 didn't bring the window back"
press cmd-w && [[ "$(state windowOpen)" == False ]] || fail "⌘W didn't close the window again"
open -g "$APP"; sleep 1.5
[[ "$(state windowOpen)" == True && "$(state pid)" == "$pid" ]] || fail "reopening the app (a Dock click) didn't bring the window back"
echo "ok   ⌘W closes the window and the music plays on; ⌘0 and the Dock bring it back"

# Adding a song to a playlist: the playlist grows by one and the page says so.
[[ "$(state addablePlaylists)" -ge 1 ]] || fail "no playlists offered to add songs to"
size() { python3 -c "import json; print([p.split(':')[-1] for p in json.load(open('$OUT/state.json'))['playlistsSize'] if p.startswith('$1:')][0])"; }
target=$(python3 -c "import json; print(json.load(open('$OUT/state.json'))['playlistsLibrary'][0])")
before=$(snapshot && size "$target")
steps "add-to-playlist 1 0 0" "wait 1" || fail "steps didn't run"
[[ "$(state toast)" == Added* ]] || fail "adding a song to a playlist didn't say so: '$(state toast)'"
after=$(snapshot && size "$target")
[[ "$after" == $((before + 1)) ]] || fail "adding a song to '$target' took it from $before songs to $after, not $((before + 1))"
echo "ok   adding a song to a playlist adds it and says so"

# Making playlists: from nothing (its page opens) and with a song in it.
steps "create-playlist Road_Trip" "wait 1" || fail "steps didn't run"
[[ "$(state toast)" == "Created Road_Trip" ]] || fail "making a playlist didn't say so: '$(state toast)'"
[[ "$(state page)" == playlist && "$(state pageTitle)" == Road_Trip ]] || fail "the new playlist's page didn't open: $(state page) '$(state pageTitle)'"
[[ "$(snapshot && size Road_Trip)" == 0 ]] || fail "a new playlist isn't empty"
steps "create-playlist Road_Trip" "wait 0.5" || fail "steps didn't run"
[[ "$(state toast)" == *"already have"* ]] || fail "a second playlist of the same name wasn't refused: '$(state toast)'"
steps "create-playlist Night_Drive -1 0" "wait 1" || fail "steps didn't run"
[[ "$(state toast)" == "Created Night_Drive with"* && "$(snapshot && size Night_Drive)" == 1 ]] || fail "a playlist made with a song doesn't hold it: '$(state toast)'"
# Playing just one song replaces the list with the empty Up Next state.
steps "play-playlist 0" "wait 0.6" || fail "couldn't play the one-song playlist"
[[ "$(state queue)" == 1 && -z "$(state upNextAll)" && "$(state enginePlaying)" == True ]] || fail "playing one song didn't clear Up Next"
in_step "playing a single song"
echo "ok   playing a single song clears Up Next while playback continues"
steps "add-to-playlist -1 1 0" "wait 1" || fail "steps didn't run"
[[ "$(snapshot && size Night_Drive)" == 2 ]] || fail "songs can't be added to a new playlist"
# What iPhone and iPad do with playlists Cadence made: rename, reorder, remove.
created=$(python3 -c "import json; print(','.join(json.load(open('$OUT/state.json'))['createdPlaylists']))")
[[ "$created" == *Road_Trip* && "$created" == *Night_Drive* ]] || fail "playlists made in Cadence aren't remembered as its own: '$created'"
steps "edit-playlist Night_Drive drop-first" "wait 1" || fail "steps didn't run"
[[ "$(snapshot && size Night_Drive)" == 1 ]] || fail "removing a song didn't take the playlist to 1 song"
steps "rename-playlist Night_Drive Late_Drive" "wait 1" || fail "steps didn't run"
python3 -c "import json,sys; s=json.load(open('$OUT/state.json')); sys.exit(0 if 'Late_Drive' in s['playlistsLibrary'] and 'Night_Drive' not in s['playlistsLibrary'] else 1)" \
    || fail "renaming a playlist didn't rename it"
echo "ok   playlists can be made (empty, or with a song), renamed and have songs removed; duplicate names are refused"

# Duplicate a playlist with repeated songs, then change the copy independently.
steps "add-to-playlist -1 0 0" "wait 0.5" "add-to-playlist -1 1 0" "wait 0.5" "play-playlist 0" "wait 0.6" || fail "couldn't prepare the original"
original=$(state queueIDs)
steps "duplicate-playlist Late_Drive Twin" "wait 1" "play-playlist 0" "wait 0.6" || fail "couldn't duplicate a playlist"
[[ "$(state pageTitle)" == Twin && "$(state queueIDs)" == "$original" ]] || fail "the duplicate didn't open with the same songs in order"
steps "edit-playlist Twin drop-first" "wait 1" || fail "couldn't edit the duplicate"
[[ "$(snapshot && size Twin)" == 2 && "$(size Late_Drive)" == 3 ]] || fail "editing the duplicate affected the original"
steps "duplicate-playlist Road_Trip" "wait 1" || fail "couldn't duplicate an empty playlist"
[[ "$(state pageTitle)" == "Road_Trip Copy" && "$(size 'Road_Trip Copy')" == 0 ]] || fail "wrong name or songs for an empty duplicate"
steps "duplicate-mine" || fail "couldn't duplicate in My Playlists"
[[ "$(state duplicatedMine)" == True ]] || fail "My Playlists didn't keep the folder, unique name and independent song list"
echo "ok   duplicates keep song order, repeats, unavailable songs and folders, and can be edited independently"

# Adding an entire album to an existing or new playlist (Apple Music and My Playlists).
steps "add-album-to-playlist Road_Trip" "wait 1" || fail "couldn't add an album to a playlist"
[[ "$(state toast)" == Added* && "$(snapshot && size Road_Trip)" == 5 ]] || fail "adding an album to Road_Trip gave $(size Road_Trip) songs, toast '$(state toast)'"
steps "create-playlist-album Full_Album" "wait 1" || fail "couldn't create a playlist from an album"
[[ "$(state toast)" == "Created Full_Album with"* && "$(snapshot && size Full_Album)" == 5 ]] || fail "creating a playlist from an album gave $(size Full_Album) songs, toast '$(state toast)'"
steps "add-album-mine" || fail "couldn't add an album in My Playlists"
[[ "$(state addedAlbumMine)" == True ]] || fail "adding an album to My Playlists didn't add all songs in order"
echo "ok   adding an entire album works for existing and new playlists in Apple Music and My Playlists"

pkill -f "$APP/Contents/MacOS/Cadence" || true

# Artwork from the real library: every source must draw.
scripts/artwork.sh | sed 's/^/     artwork: /' || fail "artwork didn't draw; see build/audit/out/report.txt"
echo "PASS"
