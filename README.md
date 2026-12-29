# ScanSnap button scanner

Watches a Fujitsu ScanSnap over USB and scans when its Scan button is pressed.
It has two modes, read from a mode file on every button press.

| Mode | What it does | Where it goes |
|------|--------------|---------------|
| `document` (default) | 300 dpi, cleaned up for reading (whitened, normalised, sharpened), all pages in one PDF | `CONSUME_PATH` (Paperless) |
| `photo` | 600 dpi colour, cropped to the print by the scanner driver, no other processing, one file per side | Immich (queued in `PHOTO_PATH`) |

Document pages are not straightened here. Set `PAPERLESS_OCR_DESKEW=true` in
Paperless, which straightens them from their text. The driver's own
`--swdeskew` is not used for documents because it can turn a straight page and
cut part of it off.

A document can be as long as you like. A scan is only stopped when no new page
has arrived for `DOC_TIMEOUT` seconds (default 120; `PHOTO_TIMEOUT`, default 600, for photos).
The PDF is delivered only when every page is in it. If it can't be made, the
untouched pages are kept in `PHOTO_PATH/failed/scan-<time>/` and the heartbeat
reports `/fail`.

In photo mode with `PHOTO_SOURCE=ADF Duplex`, each print gives two files,
`photo-<time>-01-front.jpg` and `photo-<time>-01-back.jpg`, so writing on the
back stays with the picture. Use `ADF Front` to skip the backs.

Photo mode turns itself back to document mode after `PHOTO_MODE_RESET`
seconds (default two hours), so a forgotten toggle doesn't send the next letter
to the photo library.

## Photos into Immich

With `IMMICH_URL` and `IMMICH_API_KEY` set, photos are handed to Immich the
way Paperless takes documents: each file is uploaded, then deleted from
`PHOTO_PATH` once Immich has it. Immich keeps the original file.

- The front and back of each print become an Immich **stack**: the front shows
  in the timeline, with the back underneath it.
- `IMMICH_ALBUM_ID` (optional) adds every scan to that album.
- If Immich is down or refuses the key, files stay in `PHOTO_PATH`, the
  heartbeat reports `/fail`, and the upload is retried every `IMMICH_RETRY`
  seconds (default 300). Re-uploads are safe: Immich recognises a file it
  already has.
- The date Immich shows is the scan time. Correct old photos in Immich with
  Edit date.

Create the API key in Immich (Account settings → API keys) with the
`asset.upload` and `stack.create` permissions, plus `albumAsset.create` when
using an album. Keep it out of this repository.

Without Immich settings, photos stay in `PHOTO_PATH` for you to collect.

## Photos from another scanner

A scanner that saves to a network folder, such as a ScanSnap iX1600 with a
**Scan to Network Folder** profile, can use the same route into Immich. Set
`PHOTO_INBOX` to a folder inside the container that the scanner's share writes
to. `/photos/inbox` needs no extra mount: it is `PHOTO_PATH/inbox` on the host.

- JPEG and TIFF files are taken once they have stopped changing for
  `PHOTO_INBOX_SETTLE` seconds (default 15), queued in `PHOTO_PATH`, and
  uploaded like any other photo. Anything else is left in the folder and logged.
- They are not cropped or altered: the other scanner has done that.
- Each file is its own photo. Fronts and backs are not stacked, because a
  scanner that skips blank backs leaves no reliable way to pair them.
- It works whether or not a USB scanner is attached. While photos upload, a
  press of the USB scanner's button has to wait.

This container does not provide the network share. Any SMB server that writes to
the folder will do.

## Safety net in document mode

A photo scanned in document mode is whitened for good. So before the clean-up,
each page gets a photo score: the percentage of its paper area in mid-tones,
leaving out the scanner background. Letters score close to 0; photos 40 or
more. Each page's score is in the log.

When a page scores `PHOTO_DETECT` (default 30) or more, its untouched scan is
saved as `PHOTO_PATH/review/check-<time>-p<page>.jpg` (not uploaded) and, if
`HA_WEBHOOK_URL` is set, Home Assistant is told. The PDF still goes to
Paperless. Switch to photo mode and rescan, then clear the review folder.

A Home Assistant automation to pass it on:

```yaml
automation:
  - alias: ScanSnap scanned a photo as a document
    triggers:
      - trigger: webhook
        webhook_id: !secret scansnap_webhook_id
        allowed_methods: [POST]
        local_only: true
    actions:
      - action: notify.notify
        data:
          title: Scanned a photo as a document?
          message: >-
            Page {{ trigger.json.pages }} of {{ trigger.json.scan }} looks like a
            photo (score {{ trigger.json.score }}). Switch on photo mode and rescan.
```

Set `HA_WEBHOOK_URL` to `http://<home-assistant>:8123/api/webhook/<id>`.

## Switching mode

The mode lives in `CONFIG_PATH/mode`. Change it any of these ways:

```bash
curl -X POST -d photo http://127.0.0.1:8099/mode
```

```bash
curl -X POST -d document http://127.0.0.1:8099/mode
```

```bash
docker exec scansnap sh -c 'echo photo > /config/mode'
```

`GET /mode` returns the current mode as plain text.

The API is published on `127.0.0.1:8099` by default, which Home Assistant can
reach when it runs on the same host with host networking. If Home Assistant
is elsewhere, set `MODE_API_BIND` to an address it can reach. Keep it on a
trusted network: the API has no authentication. It only accepts `document` or
`photo`.

## Home Assistant

Add a RESTful switch to `configuration.yaml`:

```yaml
switch:
  - platform: rest
    name: ScanSnap photo mode
    unique_id: scansnap_photo_mode
    resource: http://127.0.0.1:8099/mode
    body_on: photo
    body_off: document
    is_on_template: "{{ value == 'photo' }}"
    headers:
      Content-Type: text/plain
```

The switch polls the mode, so it turns itself off in Home Assistant when photo
mode times out.

## Tips for photos

- Feed fragile, curled or valuable prints in a carrier sheet.
- Prints smaller than about 5 cm may not feed reliably.
- Check the first scans: cropping is done by the driver (`--swcrop`) and
  depends on the print's edge standing out from the scanner background.
