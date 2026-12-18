import React from 'react';
import { Modal } from 'react-bootstrap';
import { fireEvent, render, screen } from '@testing-library/react';
import ColorPickerWidget, {
  getPopupPosition,
} from '../../../../src/apps/authoring/components/PropertyEditor/custom/ColorPickerWidget';

const rect = (top: number, left: number, width: number, height: number) =>
  ({
    top,
    left,
    width,
    height,
    bottom: top + height,
    right: left + width,
    x: left,
    y: top,
    toJSON: () => ({}),
  } as DOMRect);

const renderWidget = () =>
  render(
    <div className="component-tab overflow-hidden">
      <ColorPickerWidget
        id="palette.borderColor"
        label="Border Color"
        value="rgba(255,0,0,1)"
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />
    </div>,
  );

describe('ColorPickerWidget', () => {
  beforeAll(() => {
    // react-color draws its checkerboard on a canvas, which jsdom doesn't implement.
    jest.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(null);
  });

  afterAll(() => {
    jest.restoreAllMocks();
  });

  test('clicking the swatch opens the picker outside the clipping property panel', () => {
    const { container } = renderWidget();
    expect(document.querySelector('.color-picker-widget')).toBeNull();

    fireEvent.click(screen.getByTestId('color-swatch-palette.borderColor'));

    const popup = document.querySelector('.color-picker-widget') as HTMLElement;
    expect(popup).not.toBeNull();
    // MER-6281: inside the panel's `overflow: hidden` the picker was clipped out of view.
    expect(container.contains(popup)).toBe(false);
    expect(popup.style.position).toBe('fixed');
  });

  test('inside a modal, the picker renders in the modal so it stays in front and keeps focus', () => {
    render(
      <Modal show onHide={jest.fn()}>
        <Modal.Body>
          <ColorPickerWidget
            id="palette.backgroundColor"
            label="Background Color"
            value="rgba(255,0,0,1)"
            onChange={jest.fn()}
            onBlur={jest.fn()}
          />
        </Modal.Body>
      </Modal>,
    );

    fireEvent.click(screen.getByTestId('color-swatch-palette.backgroundColor'));

    const popup = document.querySelector('.color-picker-widget') as HTMLElement;
    const modal = document.querySelector('.modal') as HTMLElement;
    expect(popup).not.toBeNull();
    expect(modal.contains(popup)).toBe(true);
    // Bootstrap's .modal sits at z-index 1055; the picker must be above it.
    expect(Number(popup.style.zIndex)).toBeGreaterThan(1055);

    const hexInput = popup.querySelector('input') as HTMLInputElement;
    hexInput.focus();
    expect(document.activeElement).toBe(hexInput);
  });

  test('clicking outside the picker closes it', () => {
    renderWidget();
    fireEvent.click(screen.getByTestId('color-swatch-palette.borderColor'));
    expect(document.querySelector('.color-picker-widget')).not.toBeNull();

    fireEvent.mouseDown(document.body);
    expect(document.querySelector('.color-picker-widget')).toBeNull();
  });

  test('clicking the swatch again closes the picker', () => {
    renderWidget();
    const swatch = screen.getByTestId('color-swatch-palette.borderColor');
    fireEvent.click(swatch);
    fireEvent.mouseDown(swatch);
    fireEvent.click(swatch);
    expect(document.querySelector('.color-picker-widget')).toBeNull();
  });
});

describe('getPopupPosition', () => {
  const popup = { width: 220, height: 310 };
  const viewport = { width: 1500, height: 830 };

  test('opens below the swatch, right-aligned with it, when there is room', () => {
    expect(getPopupPosition(rect(100, 1440, 36, 14), popup, viewport)).toEqual({
      top: 122,
      left: 1256,
    });
  });

  test('opens above the swatch when it would run past the bottom of the viewport', () => {
    // Swatch near the bottom of the panel, where the bug report's text box colors sit.
    expect(getPopupPosition(rect(607, 1440, 36, 14), popup, viewport)).toEqual({
      top: 289,
      left: 1256,
    });
  });

  test('stays inside the viewport when there is no room above or below', () => {
    const { top, left } = getPopupPosition(rect(200, 10, 36, 14), popup, {
      width: 1500,
      height: 400,
    });
    expect(top).toBe(82);
    expect(left).toBe(8);
  });
});
