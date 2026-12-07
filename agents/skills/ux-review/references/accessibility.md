# Accessibility pass

Adapted from `fixing-accessibility` (github.com/ibelick/skills, MIT).

`scripts/a11y-check.sh` runs axe-core on the open page and settles what
the DOM proves: accessible names, labels, alt text, contrast, `lang`,
ARIA attributes. Do not restate its results by hand; turn each critical
or serious violation into a finding, one per rule, with its selectors.

What follows is what axe cannot see. Walk it on each screen touched, with
the keyboard only, at desktop width.

## Keyboard

- Tab reaches every control in reading order; nothing is reachable by
  mouse alone (hover menus, drag only, a `div` with a click handler).
- Focus stays visible on every stop, including on the primary colour.
- No `tabindex` above 0; no focus trapped outside a dialog.

## Dialogs and overlays

- Opening one moves focus inside it, Tab cycles inside, Escape closes it.
- Closing it gives focus back to the control that opened it.
- Opening it does not scroll the page behind.

## Forms and errors

- After a failed submit, focus or an `aria-live` region brings the user
  to the error; the error sits next to its field, linked by
  `aria-describedby`, with `aria-invalid` on the field.
- Required fields are announced, not only marked by colour or an
  asterisk.
- A disabled submit says why.

## State and announcements

- An expandable control carries `aria-expanded`; tabs carry the selected
  state.
- A loading or saved state is announced (status text, `aria-busy`), not
  only shown by a spinner or a toast that vanishes.
- No information carried by colour alone (disabled, error, status).

## Motion and media

- Non-essential motion stops under `prefers-reduced-motion`.
- No media with sound plays on its own.

## Writing the recommendation

Prefer the native element (`button`, `a`, `label`) over ARIA added on a
`div`; the smallest change that fixes it, never a refactor. On a DSFR
project, name the DSFR component that already handles it and the RGAA
criterion.
