import React, { Fragment, useCallback } from 'react';
import { useSelector } from 'react-redux';
import { withPreviewContextUrl } from '../../../../phoenix/preview_context';
import { selectIsGraded, selectPreviewMode } from '../../store/features/page/slice';

interface LessonDeadlineDialogProps {
  lateSubmit: 'allow' | 'disallow';
  onClose: () => void;
  overviewURL: string;
}

/**
 * Displays the deadline message and handles navigation on close.
 * If the instructor allows late work, closing the notice leaves the student
 * on the lesson. For a graded exam that disallows late work, DeadlineTimer
 * confirms submission first because closing the dialog takes the student away.
 */
const LessonDeadlineDialog: React.FC<LessonDeadlineDialogProps> = ({
  lateSubmit,
  onClose,
  overviewURL,
}) => {
  const isPreviewMode = useSelector(selectPreviewMode);
  const graded = useSelector(selectIsGraded);
  const handleCloseModalClick = useCallback(() => {
    onClose && onClose();
    if (lateSubmit === 'disallow') {
      if (!graded || isPreviewMode) {
        window.location.reload();
      } else {
        window.location.href = withPreviewContextUrl(overviewURL);
      }
    }
  }, [graded, isPreviewMode, lateSubmit, onClose, overviewURL]);

  return (
    <Fragment>
      <div className="modal-backdrop in" style={{ display: 'block', opacity: '0.5' }}></div>
      <div
        className="finishedDialog modal in"
        tabIndex={-1}
        role="dialog"
        aria-labelledby="modalDialogContent"
        style={{
          display: 'block',
          minHeight: '250px',
          height: 'unset',
          width: '500px',
          top: '20%',
          left: '50%',
        }}
      >
        <div className="modal-header" style={{ border: 'none', marginBottom: '50px' }}>
          <button
            onClick={handleCloseModalClick}
            type="button"
            className="close icon-clear"
            title="Close feedback window"
            aria-label="Close feedback window"
            data-dismiss="modal"
          />
        </div>
        <div className="modal-body" style={{ textAlign: 'center' }}>
          {lateSubmit === 'allow' ? <LateSubmitAllowedMessage /> : <LateSubmitDisallowedMessage />}
        </div>
      </div>
    </Fragment>
  );
};

const LateSubmitAllowedMessage: React.FC = () => {
  return (
    <div>
      {' '}
      <h1 className="text-2xl">Submission Deadline Passed</h1>
      <p className="text-base">
        The deadline for this activity has passed. You can still submit your work for grading, but
        it will be marked as late.
      </p>
    </div>
  );
};

const LateSubmitDisallowedMessage: React.FC = () => {
  return (
    <div>
      <h1 className="text-2xl">Submission Deadline Passed</h1>
      <p className="text-base">
        The deadline for this activity has passed. Your work so far has been submitted. You can no
        longer submit additional work for grading.
      </p>
    </div>
  );
};

export default LessonDeadlineDialog;
