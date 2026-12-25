# Page screenshots

`browser-fetch --screenshot` renders a page in Camoucat and saves it as a PNG ([command line](../../../packages/browser-fetch/browser_fetch/cli.py), [render](../../../packages/browser-fetch/browser_fetch/session.py)).

Capture the part of the page a window shows, or the full page:

```sh
browser-fetch --screenshot https://example.org/
browser-fetch --screenshot --full-page https://example.org/
```

Verify that the printed path names a PNG.

The image is saved where [binary bodies](README.md#content-types) are, under a new name each time, and its path is printed instead of the page's text.
With `--json`, the record keeps the text and names the path in `screenshot`.
The image has the size of the fingerprint's window in CSS pixels; `--full-page` keeps that width and takes the page's full height.
A redirect to another host or an HTTP error saves no image and is reported as for any fetch.
