# Translations for the dgpu-toggle GNOME Shell extension

The extension UI uses gettext with English as the source language (msgid).
Simplified Chinese translations live in `zh_CN.po`; the translation template is
`dgpu-toggle@suran-g.github.io.pot` (the metadata `gettext-domain` is the
extension UUID).

The extension strings are marked with `_('...')` in `extension/extension.js`.
To regenerate the POT template after changing UI strings, run from the
repository root (requires GNU gettext's `xgettext`):

```bash
xgettext \
  --language=JavaScript \
  --keyword=_ \
  --from-code=UTF-8 \
  --add-comments=Translators \
  --package-name=dgpu-toggle \
  --package-version="$(cat VERSION)" \
  --output=extension/po/dgpu-toggle@suran-g.github.io.pot \
  extension/extension.js
```

To update an existing translation, merge the refreshed template into the PO
file with:

```bash
msgmerge --update --backup=none extension/po/zh_CN.po \
  extension/po/dgpu-toggle@suran-g.github.io.pot
```

Compile it for a local check (packaging/install deployment of compiled
translations is handled separately):

```bash
msgfmt --check -o /tmp/dgpu-toggle.mo extension/po/zh_CN.po
```

Add a new language as `extension/po/<lang>.po` with the same UTF-8 header and
translate every non-empty msgid. Keep `msgid` strings unchanged: they are the
English source text used by the extension.
