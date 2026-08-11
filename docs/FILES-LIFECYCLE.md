# Files and lifecycle smoke

This is the physical-device experiment for the active Home/Files/lifecycle
slice. It is evidence capture, not a promise that iOS will keep arbitrary CPU
work alive indefinitely.

## Simulator download-to-VLC gate

Run the complete live proof with:

```sh
make runtime-yt-dlp-vlc-proof
```

The first target installs current yt-dlp and certifi through embedded ARM64
Python, relaunches into the committed package generation, downloads the named
fixture into `Documents/Home/Downloads`, and requires streamed download output.
The second target verifies the deployed Files-sharing plist flags, locates the
companion PaperKite checkout by its `github.com/pankaj28843/paperkite` origin,
and reuses PaperKite's source-built VLC simulator harness. It copies the media
into VLC's sandbox, requires the SHA-256 to remain identical, launches VLC with
the file URL, verifies the expected VLC executable, and requires changing
screenshots during playback.

Evidence is written under `.artifacts/runtime-vlc-playback/`. This simulator
gate proves the app-owned Home path, deployed Files declarations, exact-byte
handoff, and playback. It does not replace the physical Files UI and lifecycle
experiment below.

## Files boundary

1. Unlock the paired device and run `make deploy-iphone` or
   `make deploy-ipad` until the launch step succeeds.
   For a crash replay, run `make debug-iphone` instead: it rebuilds and
   installs, then launches through the wireless CoreDevice tunnel with a live
   console attached. `make device-console IOS_DEVICE_UDID=...` attaches to the
   already-installed build. Neither target adds a command timeout; stop the
   console with Control-C after collecting the evidence.
2. In the Files app, open **On My iPhone/iPad → CommandWorkspace → Home** and
   create `from-files.txt` with the text `from Files`.
3. Open CommandWorkspace, open **Home**, and confirm `from-files.txt` appears
   in the listing.
4. In the terminal, run:

   ```sh
   cat ~/from-files.txt
   ```

   Record the visible text and exit status. This is the imported-file shell
   read that simulator UI tests cannot replace.
5. Run:

   ```sh
   printf 'from shell\n' > ~/from-shell.txt
   ```

   Confirm the file appears in **Home**, then use its export action and save it
   back through the system document picker. Record the destination and the
   exported text.

The app's supported boundary is the app-owned `Documents/Home` directory. The
picker import action copies an external item into that directory; it does not
retain an external security-scoped URL as a shell path. Existing Home files
are never overwritten by an import with the same name.

## Lifecycle boundary

1. Start a bounded foreground command such as `sleep 120` and confirm the
   terminal shows it running.
2. Put the app in the background and record the time. The app requests iOS's
   finite background grace period and persists the run before suspension.
3. Return to the app before and after the grace period expires. If expiration
   fires, the runtime receives an interrupt request and the run settles through
   its normal provider event path. If the process is terminated, relaunch must
   show `interrupted`, never `running`.
4. Repeat with the app terminated from the task switcher while the command is
   running. Record the relaunch status and the last visible output.

Record these fields in the capsule status snapshot:

- device model and OS;
- deploy build, install, and launch result separately;
- Files path used and imported/exported names;
- command transcript and exit/status label;
- whether the app was resumed, expired, or terminated;
- any exact system error or unavailable boundary.

Do not report a physical result when the device is locked or when only the
signed install completed. The current paired-device blocker is the launch
error `Unable to launch ... because the device was not, or could not, be
unlocked` (`Locked`).
