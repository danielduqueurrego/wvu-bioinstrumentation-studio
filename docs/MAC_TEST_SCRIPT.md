# Mac test script

Thank you for testing the Mac version of WVU Bioinstrumentation Studio. Nobody on the project has a Mac, so your results are the only evidence that it works with a real board. You do not need to know how the app is built.

WVU Bioinstrumentation Studio is teaching software. It is not a medical device: never use it, or anything you record with it, for diagnosis, treatment, or decisions about anyone's health.

## What you need

- A Mac with macOS 13 (Ventura) or later. Note its macOS version and chip: Apple menu > **About This Mac**.
- The Arduino UNO R4 WiFi board the maintainer lends you. It already has the WVU firmware; this Mac version cannot install firmware.
- A USB cable that fits both the board (USB-C) and your Mac.
- For some items: the pulse-oximetry circuit, a USB flash drive you can erase, Arduino IDE, and a second board. Each item says what it needs.

## How to work

- Do **one item at a time**, in order, and write down the result before the next one.
- Use only this app with the board. Close Arduino IDE and other serial programs unless an item asks for them.
- If anything looks wrong, stop, take a screenshot, and note what you clicked just before.
- After each session, send the maintainer:
  - the **log folder**: in Finder choose **Go > Go to Folder…**, enter `~/Library/Logs/WVU Bioinstrumentation Studio`, and compress the folder (Control-click > **Compress**);
  - the **recording folder** of each recording you made (the default is `Documents/BMEG 420L`), also compressed;
  - your notes, with the app version (app menu > **About WVU Bioinstrumentation Studio**), date, and result of each item.

For each item, write **pass**, **fail**, or **not run**, and anything you noticed.

## Items

### 1. Install and first start

1. Open the `.dmg` file the maintainer sent and drag **WVU Bioinstrumentation Studio** to **Applications**.
2. Open it from Applications. A test build is not signed by Apple yet, so macOS refuses to open it the first time.
3. Open **System Settings > Privacy & Security**, scroll down, and click **Open Anyway** next to the message about WVU Bioinstrumentation Studio. Confirm.
4. If macOS asks whether the app may access files in your **Documents** folder, click **Allow** and copy the exact text it showed into your notes.

**Pass:** the window opens with the header, the setup cards, and Live signals. Note anything that looks cut off, overlapping, or hard to read, with a screenshot.

### 2. Simulator recording

1. Leave **Source** on Simulator. Choose the lab **General Analog — Development**, a 60-second duration, and select **Start recording**.
2. Wait for it to finish. Select **Show in folder**.

**Pass:** the plots move and carry the SIMULATED DATA watermark; the recording ends by itself after 60 s; Finder opens with the recording selected inside `Documents/BMEG 420L`; the folder has `.bmeg`, `.csv`, and `.metadata.json` files with the same name.

### 3. Output folder

1. In **Session setup**, type `Lab6/Trial1` as the Output folder. The preview under it should end in `BMEG 420L/Lab6/Trial1`.
2. Make a 10-second Simulator recording.

**Pass:** Finder shows a folder `Lab6` with a folder `Trial1` inside, holding the recording (not one folder named `Lab6\Trial1` or `Lab6:Trial1`). Set the Output folder back to empty.

### 4. The board is found

1. Connect the board with the USB cable. Select **Refresh Board**.

**Pass:** the Board list shows the board **once**, named like `Arduino UNO R4 WiFi — /dev/cu.usbmodem…`; after a moment the chip says **Ready on /dev/cu.usbmodem…**. No Restore WVU Firmware or Repair Arduino tools button appears. Note the full port name.

### 5. Another program holds the board (needs Arduino IDE)

1. In Arduino IDE, select the board's port and open **Serial Monitor**.
2. In this app, select **Verify Firmware**.
3. Close Serial Monitor and Arduino IDE completely, then select **Verify Firmware** again.

**Pass:** step 2 reports that another program is using the board (chip **Port busy**); step 3 ends with **Ready**.

### 6. Hardware recording, timed

1. Choose **Source: Hardware** and the lab **ECG — Course Capture**. Nothing needs to be connected to the inputs.
2. Record for 60 seconds and let it finish by itself.

**Pass:** the recording ends after 60 s with no error, and the result card says the recording is complete. Send this recording's files.

### 7. Stop during a timed recording

1. Start a 60-second hardware recording and select **Stop recording** after about 20 seconds.

**Pass:** the recording is saved, shorter than 60 s, with no error.

### 8. Unplug during a recording

1. Start a 60-second hardware recording. After about 20 seconds, unplug the USB cable.
2. Wait 10 seconds, plug it back in, select **Refresh Board**, and then **Verify Firmware**.

**Pass:** the app reports that the board was disconnected and saves what was recorded until then (the Last recording card shows it); after reconnecting, the board is **Ready** again. Note the exact message the app showed.

### 9. Pulse oximetry at 1 ms (needs the pulse-oximetry circuit)

1. Connect the circuit as the maintainer showed you. Choose **Pulse Oximetry — TX + RX Raw Capture** and record 60 seconds with a finger on the sensor.

**Pass:** no error; the plots show the LED states. Send the recording; the maintainer checks its timing.

### 10. Long recording on battery with the window covered

1. Unplug the Mac's charger. Start an **Until stopped** hardware recording with **General Analog — Development**.
2. Open another app in full screen over it, or minimize this app's window, and leave the Mac alone for 10 minutes. Do not close the lid.
3. During the recording, open **Terminal** and run `pmset -g assertions`. Save the output in your notes.
4. Return to the app and select **Stop recording**.

**Pass:** the Mac did not sleep; the recording has no error; the `pmset` output lists `PreventUserIdleSystemSleep` with a line naming WVU Bioinstrumentation Studio. Send the recording.

### 11. Quitting during a recording

Do each part with a new **Until stopped** recording (Simulator is fine):

1. Press **⌘Q** about 10 seconds into the recording.
2. Start the app again and a new recording, then Control-click the app's icon in the Dock and choose **Quit**.
3. Start the app again and a new recording, then close the window with its red close button.

**Pass:** each time the app says the recording is being saved, then quits by itself, and the recording appears in the recording folder with `.bmeg`, `.csv`, and `.metadata.json` files. Note any part where the app quit at once without that message, and whether a `.bmeg.part` file was left.

### 12. USB flash drive as Project folder (needs a flash drive you can erase)

1. In **Disk Utility**, erase the flash drive as **ExFAT**.
2. In **Project folder**, select **Browse** and choose the flash drive. Allow access if macOS asks (note the text).
3. Make a 10-second hardware recording.
4. Quit the app, eject and unplug the drive, start the app again, and look at the Project folder card.

**Pass:** step 3 saves a complete recording on the drive; step 4 says the Project folder is not available, and does not create it somewhere else. Choose your Documents folder again afterwards.

### 13. A board without the WVU firmware (needs a second board from the maintainer)

1. Connect only the second board, which runs a different sketch. Select **Refresh Board**.

**Pass:** the chip says **No WVU firmware**; the advice says to restore the WVU firmware **on a Windows computer**; the only firmware button is **Verify Firmware**.

### 14. Two boards

1. Connect both boards. Select **Refresh Board**.

**Pass:** the Board list shows exactly two entries, one per board.

### 15. Copy and paste

1. Open **Advanced details** (at the bottom of the page) and select some text; press **⌘C** and paste it into Notes.
2. In the Board card, select **Copy diagnostics** if it is shown, and paste into Notes.

**Pass:** both pastes work.

## Sending results

Send your notes and the compressed folders to the maintainer after each session. Questions about an item are welcome at any time; a result that is unclear is more useful reported as it happened than repeated until it passes.
