/**
 * @jest-environment node
 */
import fs from 'fs';
import path from 'path';
import postcss, { Rule } from 'postcss';
import * as sass from 'sass';

// Regression test for MER-6281: the ColorPickerWidget positions its `.color-picker-widget`
// popup absolutely (inline `top: 25px`) relative to a `position: relative` wrapper around
// the swatch. Global stylesheet rules that set positioning offsets on `.color-picker-widget`
// (especially with !important) override that and push the picker out of view.

const ASSETS_ROOT = path.resolve(__dirname, '../..');
const STYLESHEETS = ['src/components/activities/adaptive/AdaptiveAuthoring.scss'];

const OFFSET_PROPS = new Set(['top', 'left', 'right', 'bottom', 'inset']);

const findOffendingRules = (scssPath: string): string[] => {
  // compileString (rather than compile) sidesteps a dart-sass/jest incompatibility in sass's
  // filesystem path canonicalization; loadPaths still resolves any relative imports.
  const { css } = sass.compileString(fs.readFileSync(scssPath, 'utf8'), {
    loadPaths: [path.dirname(scssPath)],
  });
  const root = postcss.parse(css);
  const offenders: string[] = [];

  root.walkRules((rule: Rule) => {
    const targetsWidget = rule.selectors.some((selector) =>
      /\.color-picker-widget(?![\w-])/.test(selector),
    );
    if (!targetsWidget) return;

    rule.walkDecls((decl) => {
      if (OFFSET_PROPS.has(decl.prop.toLowerCase())) {
        offenders.push(
          `${rule.selector.replace(/\s+/g, ' ')} { ${decl.prop}: ${decl.value}${
            decl.important ? ' !important' : ''
          } }`,
        );
      }
    });
  });

  return offenders;
};

describe('color picker widget global styles (MER-6281)', () => {
  test.each(STYLESHEETS)('%s does not override .color-picker-widget positioning', (relPath) => {
    const scssPath = path.join(ASSETS_ROOT, relPath);
    expect(fs.existsSync(scssPath)).toBe(true);

    const offenders = findOffendingRules(scssPath);

    if (offenders.length > 0) {
      throw new Error(
        `ColorPickerWidget positions .color-picker-widget relative to its swatch (inline top: 25px), ` +
          `but ${path.basename(scssPath)} sets positioning offsets that override it and push ` +
          `the picker out of view:\n  - ${offenders.join('\n  - ')}`,
      );
    }
    expect(offenders).toEqual([]);
  });
});
