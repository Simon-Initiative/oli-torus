import React, {
  CSSProperties,
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from 'react';
import { ColorResult, RGBColor, SketchPicker } from 'react-color';
import ReactDOM from 'react-dom';

interface ColorPickerProps {
  id: string;
  label: string;
  value: string;
  onChange: (colorValue: string) => void;
  onBlur: (id: string, colorValue: string) => void;
}

// Gap between the swatch and the picker, and the minimum distance kept from the viewport edges.
const POPUP_GAP = 8;
const VIEWPORT_MARGIN = 8;
// Above Bootstrap's modal layer (.modal is 1055) so the picker shows in front of an open modal.
const POPUP_Z_INDEX = 1060;

const getColorValueString = (value: ColorResult) => {
  return `rgba(${value.rgb.r},${value.rgb.g},${value.rgb.b},${value.rgb.a})`;
};

const getRGBColorValue = (value?: string): RGBColor => {
  if (value) {
    const parts = value.replace('rgba(', '').replace(')', '').split(',');
    const [r, g, b, a = '100'] = parts;
    return { r: parseInt(r, 10), g: parseInt(g, 10), b: parseInt(b, 10), a: parseFloat(a) };
  }
  return { r: 255, g: 255, b: 255, a: 100 };
};

// Places the picker below the swatch, right-aligned with it. If it would run past the bottom of
// the viewport it opens above the swatch instead, and it is always kept inside the viewport.
export const getPopupPosition = (
  swatch: DOMRect,
  popup: { width: number; height: number },
  viewport: { width: number; height: number },
): { top: number; left: number } => {
  let top = swatch.bottom + POPUP_GAP;
  if (top + popup.height > viewport.height - VIEWPORT_MARGIN) {
    const above = swatch.top - POPUP_GAP - popup.height;
    top = above >= VIEWPORT_MARGIN ? above : viewport.height - VIEWPORT_MARGIN - popup.height;
  }
  top = Math.max(VIEWPORT_MARGIN, top);

  const maxLeft = viewport.width - VIEWPORT_MARGIN - popup.width;
  const left = Math.max(VIEWPORT_MARGIN, Math.min(swatch.right - popup.width, maxLeft));

  return { top, left };
};

const ColorPickerWidget: React.FC<ColorPickerProps> = (props) => {
  const color = getRGBColorValue(props.value);
  const [displayPicker, setDisplayPicker] = useState(false);
  const [position, setPosition] = useState<{ top: number; left: number } | null>(null);
  const [portalContainer, setPortalContainer] = useState<HTMLElement | null>(null);
  const swatchRef = useRef<HTMLDivElement>(null);
  const pickerRef = useRef<HTMLDivElement>(null);

  const updatePosition = useCallback(() => {
    if (!swatchRef.current || !pickerRef.current) return;
    const popupRect = pickerRef.current.getBoundingClientRect();
    setPosition(
      getPopupPosition(
        swatchRef.current.getBoundingClientRect(),
        { width: popupRect.width, height: popupRect.height },
        { width: window.innerWidth, height: window.innerHeight },
      ),
    );
  }, []);

  // The picker is rendered in a portal (see below) with fixed positioning, so it is placed
  // against the viewport. Measure it before paint, and follow the swatch when the panel scrolls.
  useLayoutEffect(() => {
    if (!displayPicker) {
      setPosition(null);
      return;
    }
    updatePosition();
    window.addEventListener('resize', updatePosition);
    window.addEventListener('scroll', updatePosition, true);
    return () => {
      window.removeEventListener('resize', updatePosition);
      window.removeEventListener('scroll', updatePosition, true);
    };
  }, [displayPicker, updatePosition]);

  useEffect(() => {
    if (!displayPicker) return;
    const handleClickOutside = (event: MouseEvent) => {
      const target = event.target as Node;
      if (pickerRef.current?.contains(target) || swatchRef.current?.contains(target)) return;
      setDisplayPicker(false);
    };
    document.addEventListener('mousedown', handleClickOutside);
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [displayPicker]);

  const colorDiv: CSSProperties = {
    width: '36px',
    height: '14px',
    borderRadius: '2px',
    border: '1px solid black',
    background: `rgba(${color.r}, ${color.g}, ${color.b}, ${color.a})`,
    cursor: 'pointer',
  };

  // Rendered in a portal so the property panel's `overflow: hidden` can't clip it (MER-6281).
  // It stays invisible until it has been measured and placed.
  const popup: CSSProperties = {
    position: 'fixed',
    zIndex: POPUP_Z_INDEX,
    top: position?.top ?? 0,
    left: position?.left ?? 0,
    visibility: position ? 'visible' : 'hidden',
  };

  return (
    <div className="d-flex justify-content-between">
      <span className="form-label">{props.label}</span>
      <div>
        <div
          ref={swatchRef}
          style={colorDiv}
          onClick={() => {
            if (!displayPicker) {
              // Inside a modal (e.g. the Feedback or popup Configure editor), render into the modal
              // so the picker stays inside its focus trap; otherwise render into document.body.
              setPortalContainer(
                (swatchRef.current?.closest('.modal') as HTMLElement | null) ?? document.body,
              );
            }
            setDisplayPicker((shown) => !shown);
          }}
          data-testid={`color-swatch-${props.id}`}
        ></div>
        {displayPicker && portalContainer
          ? ReactDOM.createPortal(
              <div style={popup} className="color-picker-widget" ref={pickerRef}>
                <SketchPicker
                  color={color}
                  onChangeComplete={(color) => {
                    props.onChange(getColorValueString(color));
                    props.onBlur(props.id, getColorValueString(color));
                  }}
                />
              </div>,
              portalContainer,
            )
          : null}
      </div>
    </div>
  );
};

export default ColorPickerWidget;
