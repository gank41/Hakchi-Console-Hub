# Quick Start

Hakchi Console Hub helps you organize game files on your Mac and add supported
games to a prepared classic console. This is a work-in-progress version. The
first-time SNES setup guide is a preview and has not yet been tested end to end
on a new console. A limited original-startup restore is available for some
earlier installation records; the new app flow has not yet been tested on a
console. For Sega, start with the [Genesis Mini steps](#sega-genesis-and-mega-drive-mini).

The SNES setup guide reviews a backup, tests and installs startup updates with
separate confirmations, and checks the included games. It can make a new backup
if console data changes. Keep the app open through these steps; resuming every
interrupted step after closing the app is still being developed. This new app
workflow has not been tested end to end on a new console.

Adding supported games to a prepared US SNES Classic has been tested on a
console, including restarting and playing games. Your results may vary with
the game file and console setup. Keep a backup before changing your console.

## Install or update on a Mac

1. Quit Hakchi Console Hub. Keep your existing games and backups.
2. Open the [preview release](https://github.com/gank41/Hakchi-Console-Hub/releases/tag/v0.2.7-preview)
   and download the file ending in **.dmg** under **Assets**.
3. Double-click the download. Drag the app in the direction of the arrow
   to **Applications**. Eject the disk image and open the app from **Applications**.
4. If macOS warns you, this preview has no Developer ID signature or Apple
   notarization. Read [Apple’s guidance](https://support.apple.com/102445) before
   deciding whether to open it. Installing the Mac app does not change your console.

## What you need

- An Apple silicon Mac with macOS 14 or later for the downloadable preview.
- Your game files on the Mac.
- A supported, prepared console, a controller and a TV.
- A USB cable that transfers data. Some cables only provide power.

You can add and organize games on the Mac without a console connected.
The app starts in **Easy** mode, with the main tools visible. To see additional
technical tools, open **Settings > General** and choose **Advanced**. Both modes
keep the same backups and confirmations.

## Add games to the Mac

1. Choose your console at the top of the app.
2. Choose **Add Game Files** and select your files. The app makes its own
   copies; your original files stay where they are.
3. Use **Show** to find added games, included games, Cheat Codes copies or games
   that need attention.
4. Select a game to change its name or choose box art. If the app says a game
   needs attention, read its explanation before trying to sync it.

Adding a game to the Mac does not immediately add it to the console.

## Sega Genesis and Mega Drive Mini

Choose **Sega Genesis / Mega Drive Mini** at the top of the app. This preview
is for the **first-generation Mini**. You can back up an unmodified console.
Playing added games from a USB drive requires a Mini already set up for
Hakchi USB games. Installing Hakchi on a new Sega, restoring these copies
and changing the internal game menu are still in development.

### Back up your Sega

Use version **0.2.7** or newer. Version 0.2.6 can stop before copying data
on an unmodified Mini. A blank TV with the red light on can be normal
during these steps.

1. Choose **Set Up Genesis**. Pick **Console data** for the data area,
   **Startup software** for the part that starts your Mini, or **Both** for
   two separate copies in one session. Disconnect any other consoles.
   Turn the Sega off and unplug its USB cable for ten seconds.
2. Slide power ON while unplugged. Hold RESET as you reconnect the Sega to
   your Mac with a USB data cable. Wait five seconds and release RESET.
   The TV should stay blank. The red light may stay on.
3. Confirm that the Sega is the only console connected and choose **Check & Back Up**.
   Keep the app open and the Mac awake. The temporary reader checks the model,
   copies what you selected to your Mac and checks each file against the Sega.
   If the second copy fails, the first verified copy stays in your backup folder.
4. Wait for the result. After the reader closes, switch the Mini off, unplug
   USB for ten seconds and reconnect with RESET released. Turn it on normally.
5. Choose **Show in Finder**. Keep each folder together and private. To check a
   copy later, choose **Check a Saved Backup** and select its **Genesis Mini Data**
   or **Genesis Mini Startup** folder. You can leave the console unplugged.

**What was tested?** On one unmodified Genesis Mini the reader verified a
176 MiB data copy and a separate 8 MiB startup copy. The normal menu returned
after a restart. The combined button was tested locally. Even together these
files cannot restore a Mini to factory settings. USB menu creation was tested
on the Mac. Playing the exported menu on a prepared Sega still needs testing.

### Make a separate USB game menu

1. Add your own **.md**, **.gen** or **.bin** Genesis games to the Mac library.
   Select the games you want on the USB menu. Check the list for any that
   require RetroArch and Genesis Plus GX on the console.
2. Choose **Sync to USB Drive** and choose the console’s region. The Sega can
   stay disconnected. Try an empty folder on the Mac first, or select a USB
   drive in Finder’s sidebar. Choose the drive itself, outside any subfolder.
3. Choose **Copy Games**. Wait for the app to check the files. It creates
   a separate menu for that region. Only selected added games are shown.
   The app saves the previous Hub menu at the top of the drive when updating.
   If files have changed outside the app, use an empty folder or another drive.
4. If a copy is interrupted, keep any folder beginning with **Previous**.
   Reconnect the drive and repeat the sync. Never erase a drive to fix a failed copy.
5. Eject the drive in Finder. With a prepared Sega powered off, connect the
   drive, then switch the Sega on. Turn it off before disconnecting the drive
   to return to the internal menu. Console games and saves stay on the Mini.

## Add games to a prepared US SNES Classic

1. Connect the SNES to the Mac, turn it on normally and leave its game menu on
   the TV. Choose **Connect** in the app. If another app or virtual machine is
   using the USB connection, release it there first.
2. On the SNES, open **Options** and turn off **My Game Play Demo** and
   **Classic Demo** so a demo does not start while the app is checking.
3. Check the games you want, then choose **Sync Library**. Review the games,
   folders, space and backup. Choose **Review Changes**, then follow the app's
   instructions if it asks to make a backup.
4. Follow the buttons to copy the games and update the game menu on your TV.
   Keep the app open. Restart the SNES only when the app asks you to.
5. Once the game menu appears, return to the Mac to finish. A second backup of
   the new game library is optional. If you skip it, the app keeps the previous
   copy on the SNES until the next sync can safely free that space.
6. Wait for the app to say the sync is complete before closing it.

Keep power and USB connected while the app is working. If a step stops or an
error appears, read the message and follow the app's instructions before
restarting the console or trying again. Copying a game does not guarantee it
will play; a game marked **Needs Attention** may need different support.

## Use the optional SNES player

Most US games can use the built-in player. Games from other regions are
experimental. Copying a game successfully does not guarantee it will run or save.

1. If a game needs another player, open **Set Up SNES**. After setting up game
   folders, expand **Optional compatibility player**. The app checks a temporary
   startup and asks before installing an update.
2. If you already installed the player through the guide, open your saved
   installation and choose **Check Saved Menu, Folder or Player Update…**.
   Select the saved player update. If offered, expand **Update the compatibility
   player**. Keep your previous backups. Older setups made outside the guide
   may need separate help. Do not start a new installation to replace a missing
   record.
3. Open **Sync Library**, review the games and select **Use the alternative
   SNES player for these games**. Check the list before copying.
4. **Save inside the game before pressing RESET.** Choose the game's Save option
   or wait for it to save automatically. Some games only record results after a
   full match or level. If the game has no save feature, this player can't add one.
5. Press **RESET** once and wait for the game menu before turning off the SNES.
   Returning directly to the menu without a save slot is expected. Open the same
   game again and look for your progress inside the game. The alternative player
   uses separate saves and doesn't offer console suspend points or decorative frames.

**Example for Super Bases Loaded 2.** After editing a team in **Design a Team**,
press **B** to return to the side menu. Choose **Exit** and press **A**.
Wait for **Select Mode** to appear, then give the game about 15 seconds before
pressing RESET. To see your changes later, open **Design a Team** and select
the same team. You don’t have to play a match.

**Example for NBA Jam – Tournament Edition.** In Head to Head, choose **Yes**
to keep a record and enter your initials. Finish the match. On **Final Game
Stats**, press **B** to reach **Final Score** before pressing RESET. To check
your record, enter the same initials the next time you play. Seeing your
initials during a match doesn’t mean the game has saved the result.

If saving was interrupted, leave the console at the game menu and use **Check
Interrupted Save** next to the game in the sync review. This check does not
change your progress. It looks for an interrupted copy. It can't tell whether
the game recorded a particular score or name. Follow the message for your player.
If it tells you to open the game,
open it once and check your progress before making another save.

- For a first save, the updated player can finish saving if a complete copy survived.
- For a later save, the new copy may already be in place. The player can finish
  confirming it if the new copy and the previous save both pass their checks.
- If the copies disagree, the game won't open, or your progress looks wrong,
  stop and keep your backups. Avoid starting a new game in the same slot.

## Keep your backups

Open **Settings > Storage** to find your backup folder and **Backup History**.
Keep the startup backup made for each console. Restoring a games-and-folders
layout is different from restoring game progress or startup software.

To bring an SNES library backup to another Mac:

1. In **Backup History**, select the backup and choose **Copy Backup to Another Mac**.
   Choose an empty folder or a drive with enough room. The app copies and checks
   the backup; your original remains on this Mac.
2. Bring the copied **SNES-Library** folder to the other Mac. In its **Backup
   History**, choose **Add Backup from Another Mac** and select that folder.
3. Set up the replacement SNES using its own startup backup. Select the added
   library backup and choose **Review for Replacement**. The app explains the
   available game and saved-progress steps before any console changes.

This copies added game files, artwork and saved data in the library backup. It
does not copy the original console's startup recovery files to the replacement.
The replacement workflow remains experimental and needs a two-console test.

For a replacement US SNES, Backup History can review a backup from the old
console and prepare a games-and-folders copy for the replacement's sync review.
The replacement must already be set up, and this path has not yet been tested
between two consoles or between two Macs. An experimental, separate saved-game
transfer can review certain saves and unused suspend-point slots. It cannot
transfer every save layout, and it has not yet been proven on a replacement
console. Keep both consoles' backups.

In the replacement review, you can choose eligible saved games and save a review
on your Mac. **Open Saved Review** checks the replacement again and reports
conflicting or partly present files. This is a check only; it does not copy or
repair saved progress, and a review by itself does not approve a future copy.
If Backup History shows an earlier saved-game transfer that needs checking,
keep both backups. **Check Previous Transfer** looks for its temporary files; a
matching result does not mean the saved game has been restored. An unstarted
review can be closed without changing the console or either backup.

If you need to check an earlier setup attempt, choose your US SNES in the app,
then choose **Set Up SNES**, **Check Saved Review**, and your saved review
folder. Choose **Check Saved Installation** and select that installation's
saved folder. The app checks files on the Mac without connecting to the
console. Then choose **Check Saved Menu or Folder Update** and select its saved
folder to continue at the next available step. If the update was prepared but
not installed, the app guides you through any remaining check and asks for a
new confirmation before installation.
If a saved record confirms that an update was written but its game check was
not completed, the app can recheck normal startup without writing the update
again. For an uncertain update, the app can offer a read-only inspection; that
inspection does not repair the console or authorize another write. Keep the
backup and follow the message before trying another update.

To make a separate game with cheat codes, select a game and open **Cheat Codes**.
Choose and turn on the codes you want, then choose **Create Cheat Codes Copy**.
The new copy is marked **[Cheat Code]**; your original game stays in the library.
Codes depend on the game version, so test the copy after syncing it.

## If you need help

Open **Help** in the app for more details. If the Mac cannot find the console,
check that the cable carries data, try another port and close other apps using
the console. For normal connection, do not hold RESET while turning it on.

To check for a newer app, choose **Hakchi Console Hub > Check for Updates** or
open **Settings > Updates**. Choose **Open Downloads on GitHub**, download the
installer, open it, and drag the app into Applications.

To save information for troubleshooting, choose **Tools > Export
Troubleshooting Logs**, choose where to save the ZIP file, and select **Save**.
The file stays on your Mac until you choose to share it. Logs can include
console identifiers, game names and file paths, so review them before sharing.
The ZIP does not include games, console backups, or app settings.
