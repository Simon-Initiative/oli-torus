import React from 'react';
import { classNames } from 'utils/classNames';

/**
 * Shared button primitive for token-governed React surfaces. It mirrors the HEEx
 * `OliWeb.Components.DesignTokens.Primitives.Button` classes so both stacks render the
 * same design-system buttons. Pass `href` to render a link styled as a button.
 */
export type ButtonVariant = 'secondary' | 'text';

type CommonProps = {
  variant?: ButtonVariant;
  iconLeft?: React.ReactNode;
  className?: string;
  children?: React.ReactNode;
};

type LinkButtonProps = CommonProps &
  Omit<React.AnchorHTMLAttributes<HTMLAnchorElement>, keyof CommonProps> & { href: string };

type NativeButtonProps = CommonProps &
  Omit<React.ButtonHTMLAttributes<HTMLButtonElement>, keyof CommonProps> & { href?: undefined };

export type ButtonProps = LinkButtonProps | NativeButtonProps;

const FOCUS_CLASSES =
  'focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Fill-Buttons-fill-primary';

const SHAPE_CLASSES: Record<ButtonVariant, string> = {
  // Figma "Secondary button w icon": 32px tall, 8px padding and gap.
  secondary: `inline-flex h-8 max-w-full items-center justify-center gap-2 rounded-md px-2 text-sm font-semibold leading-4 shadow-[0px_2px_4px_0px_rgba(0,52,99,0.10)] transition hover:no-underline disabled:cursor-not-allowed ${FOCUS_CLASSES}`,
  // Figma "Button/Small" link style.
  text: `inline-flex max-w-full items-center justify-center gap-1 rounded-md bg-transparent py-1 text-sm font-bold leading-4 shadow-none transition disabled:cursor-not-allowed ${FOCUS_CLASSES}`,
};

const COLOR_CLASSES: Record<ButtonVariant, string> = {
  secondary:
    'border border-Border-border-bold bg-Surface-surface-background text-Specially-Tokens-Text-text-button-secondary hover:border-Border-border-bold-hover hover:bg-Surface-surface-secondary-hover hover:text-Specially-Tokens-Text-text-button-secondary-hover disabled:border-Border-border-muted disabled:bg-transparent disabled:text-Specially-Tokens-Text-text-button-muted',
  text: 'text-Text-text-button hover:text-Text-text-button hover:underline disabled:text-Text-text-low disabled:no-underline',
};

/** Layout, size, and focus classes of a variant, without its colors. */
export const buttonShapeClasses = (variant: ButtonVariant) => SHAPE_CLASSES[variant];

/** Full classes of a variant, for elements that cannot render `Button` themselves. */
export const buttonClasses = (variant: ButtonVariant) =>
  classNames(SHAPE_CLASSES[variant], COLOR_CLASSES[variant]);

export const Button = (props: ButtonProps) => {
  const { variant = 'secondary', iconLeft, className, children, ...rest } = props;
  const classes = classNames(buttonClasses(variant), className);
  const content = (
    <>
      {iconLeft && (
        <span className="inline-flex shrink-0 items-center justify-center" aria-hidden="true">
          {iconLeft}
        </span>
      )}
      {children}
    </>
  );

  if (rest.href !== undefined) {
    return (
      <a {...(rest as React.AnchorHTMLAttributes<HTMLAnchorElement>)} className={classes}>
        {content}
      </a>
    );
  }

  return (
    <button
      type="button"
      {...(rest as React.ButtonHTMLAttributes<HTMLButtonElement>)}
      className={classes}
    >
      {content}
    </button>
  );
};
