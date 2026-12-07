# IPTV (the Nevermore IPTV project)

The app on the TV is called IPTV since 0.99.10001, with the CMHjem TV logo; the project, the repository and the APK files keep the Nevermore name.

Live TV for Google TV (Chromecast with Google TV, Google TV Streamer, TVs with Google TV built in), from an Xtream
Codes login or any M3U playlist link. Flutter, built for a TV remote.

The app ships no channels of its own: it plays the free [Free-TV](https://github.com/Free-TV/IPTV) playlist, which
every install starts with, and whatever sources you add.

## What it does

- **Sources:** Xtream Codes logins (server, username, password, checked before saving) and M3U links, any number of
  each. The free Free-TV playlist is added on first start with no login. Logins are kept in Android's encrypted
  storage and never logged.
- **Choosing channels:** tick groups (a channel the provider adds to a ticked group shows by itself), tick or untick
  single channels, rename and move channels and groups, and order the categories across sources.
- **The guide:** each login's own XMLTV guide first, then any guide a playlist names and the free
  [epgshare01](https://epgshare01.online) files you tick (UK, Norway, Sweden, Denmark, Finland, Ireland, USA, US team channels,
  Canada; the files the channels you show call for, by their countries, are ticked by themselves). Read as a stream, in the background, matched by guide id and then by name. OK on the video opens the guide over it, with the categories along the top; there is a search
  for shows.
- **Watching:** Up / Down change channel, OK opens the guide, Back twice leaves. One stream at a time (a two-connection
  login is never filled by one TV), streams stop when the app leaves the screen, Xtream channels play as MPEG-TS
  (an HLS session held its connections for over a minute after changing channel).
- **Switch-on:** a copy built with the house file's My Teams page opens on that channel when the TV switches on
  (Back brings the last channel), and its Web category is the guide's first tab after All. Without it, the last
  channel plays, as before.
- **VPN:** a one-press button that sends only this app's traffic through a WireGuard tunnel, from any VPN's WireGuard
  file (added from a phone through a one-time page on the TV, or by the install script). It refuses a UK exit.

## Build

Flutter 3.47 and the Android SDK 36; Java 17.

    flutter test
    flutter build apk --release

Release builds are signed with the key named in `android/key.properties` (not in the repo); without it they fall back
to the debug key. `tools\release.ps1 -Version X -Publish` builds the APK and publishes it as the GitHub release `vX`.

## Three screens

While watching, hold OK (or press 3 then OK, or pick Three screens on the guide's bar; on a phone, long-press the picture): the channel you were on in the big box on the left and the guide in the two smaller boxes stacked on the right (a TV draws only so many pictures at once, so three boxes), each box at the lowest bitrate the provider has: its SD copy of the channel where there is one, else HD, and the lowest rendition of an adaptive stream (a provider's superscript quality marks count too). 1 to 3 pick a box (its sound comes on); without number keys, the arrows past a guide box's edge (Up from its bar, Left past All, Right past Settings) move to the box beside, above or below. In a guide box, OK plays a channel there; on a picture box, OK offers Full screen or Guide here, and Back puts the guide back. Back with three guides leaves. On a phone, tap a box to pick it and tap the picked picture again for its menu; an upright phone stacks the boxes. A Web site chosen in a guide box opens in that box, with the pointer: Back gives the keys to the boxes again while the site plays on, OK on the box brings the pointer back, and a held OK (or a tap on the site's name) offers Full screen in the browser, From your phone and Guide here. The box with the sound is the picked one; a site box without it is muted. Each box sits in a frame in the CMHjem player's colours, with its number on red and the channel's name on white below the picture; the picked box has the ice-blue border. On a phone, a tap on that bar picks the box, and on the picked box opens its menu.

## From a phone

In the browser, hold OK for "From your phone": a page on your phone (scan the code) types into the TV's page or fills a site's sign-in form, which the TV keeps and fills in again next time. Settings > Phone serves this TV's picks as a file to download, and takes a picks file to make the TV a copy of another; `tools\install.ps1 -Backup <file>` and `-Restore <file>` do the same from a PC.

## Sync with GitHub

Settings > GitHub keeps the household's picks in a private GitHub repository: Save to GitHub puts this TV's picks file there, Load from GitHub makes this TV a copy of it, and at start the TV loads the file by itself when it changed since this TV last saved or loaded and this TV's own picks did not (when both changed, the card says so and Save or Load decides; a TV that never saved or loaded is only told the file is there). The repository and a fine-grained token for it (that one repository, Contents: read and write) come with the house code or in a picks file; nothing is typed on the TV, and the app itself carries no token.

## The picks page on the house

`ha\custom_components\nevermore_picks` is a Home Assistant integration (IPTV picks) that puts the same picks on a web page, behind an administrator's login on the house's Home Assistant, at `/iptv-picks` on its address. It reads the picks file from the GitHub repository (Load from GitHub), fetches each source's full channel list itself from the provider or the playlist, keyed as the TVs key them, and shows every group and channel: tick a group, set a channel on or off against its group, rename either, move groups, channels and the guide's categories up and down, find channels by name, and tick the epgshare01 country files every TV reads (a save also ticks the files the channels showing call for). Save to GitHub writes the file back (refusing when a TV saved since the page loaded), and every TV takes the change at its next start. The repository, token and file path are typed once into the integration's own set-up and kept in Home Assistant; the page never shows a provider's address or login. The first picks file comes from a TV's Save. `tools\deploy_ha.py --house <house>` puts the integration on a house (its tests: `ha\tests`, Python and jsdom).

## Install

- **From GitHub:** the APK on the [Releases](https://github.com/TheMarkChristie/NevermoreIPTV/releases) page, copied to
  the TV (the Downloader app, or Send Files to TV) and opened. Once installed, Settings > Update finds a newer release,
  fetches it and opens Android's installer.
- **By script, over the network:** turn on developer options and USB debugging on the TV, then
  `tools\install.ps1 -Tv <TV address>`. It can also hand in a login (`-AskLogin`), a playlist (`-M3uUrl`) or a
  WireGuard file (`-VpnConfig`); `-Pair` uses Android's Wireless debugging instead of the open port 5555.

`tools\make_brand.py` redraws the icon and the TV banner.
