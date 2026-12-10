# ScanSnap button scanner

Watches a Fujitsu ScanSnap over USB and scans when its Scan button is pressed.
It has two modes, read from a mode file on every button press.

| Mode | What it does | Where it goes |
|------|--------------|---------------|
| `document` (default) | 300 dpi, cleaned up for reading (whitened, normalised, sharpened), all pages in one PDF | `CONSUME_PATH` (Paperless) |
| `photo` | 600 dpi colour, cropped to the print by the scanner driver, no other processing, one file per side | `PHOTO_PATH` |

In photo mode with `PHOTO_SOURCE=ADF Duplex`, each print gives two files,
`photo-<time>-01-front.jpg` and `photo-<time>-01-back.jpg`, so writing on the
back stays with the picture. Use `ADF Front` to skip the backs.

Photo mode turns itself back to document mode after `PHOTO_MODE_RESET`
seconds (default two hours), so a forgotten toggle doesn't send the next letter
to the photo library.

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
