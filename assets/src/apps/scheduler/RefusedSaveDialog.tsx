import React, { useEffect, useRef } from 'react';
import { useDispatch, useSelector } from 'react-redux';
import { Modal } from 'components/modal/Modal';
import { getRefusedExams, getSaveNotice, hasOtherUnsavedChanges } from './schedule-selectors';
import {
  dismissNotice,
  dismissRefusal,
  getScheduleItem,
  undoRefusedDates,
} from './scheduler-slice';
import { RefusedExam } from './scheduling-service';

export const SAVE_BUTTON_ID = 'schedule_save_button';

const dueDateLabel = (date: Date | null) =>
  date
    ? date.toLocaleString('en-US', {
        month: 'short',
        day: 'numeric',
        hour: 'numeric',
        minute: '2-digit',
      })
    : 'None';

const Students: React.FC<{ label: string; names: string[] }> = ({ label, names }) =>
  names.length === 0 ? null : (
    <div className="mt-1">
      <p>{label}:</p>
      <ul className="ml-5 list-disc">
        {names.map((name, index) => (
          <li key={index}>{name}</li>
        ))}
      </ul>
    </div>
  );

const ExamDetails: React.FC<{ exam: RefusedExam }> = ({ exam }) => {
  const item = useSelector((state: any) => getScheduleItem(exam.id, state.scheduler.schedule));
  const savedDate =
    exam.scheduling_type === 'due_by' && exam.end_date ? new Date(exam.end_date) : null;
  const newDate = item?.scheduling_type === 'due_by' ? item.endDateTime : null;

  return (
    <div>
      <p className="font-semibold">{exam.title}</p>
      <p>Current due date: {dueDateLabel(savedDate)}</p>
      <p>Your new date: {dueDateLabel(newDate)}</p>
      <Students label="Would be cut off earlier" names={exam.cut_off} />
      <Students label="Would be marked late" names={exam.marked_late} />
    </div>
  );
};

/** Explains a save that was refused because students are taking an exam. */
export const RefusedSaveDialog: React.FC = () => {
  const exams = useSelector(getRefusedExams);
  const otherChanges = useSelector(hasOtherUnsavedChanges);
  const dispatch = useDispatch();

  if (exams.length === 0) return null;

  const count = exams.length;
  const close = () => dispatch(dismissRefusal());

  return (
    <Modal
      title="Your schedule was not saved"
      cancelLabel="Close"
      okLabel={
        count === 1
          ? 'Undo all changes to this exam only'
          : `Undo all changes to these ${count} exams only`
      }
      onOk={() => dispatch(undoRefusedDates())}
      onRequestClose={close}
      onCancel={() => document.getElementById(SAVE_BUTTON_ID)?.focus()}
    >
      <section className="flex flex-col gap-2 pt-4">
        <h6 className="flex items-center gap-2 text-sm font-semibold uppercase">
          <span aria-hidden="true">✗</span>
          <span>{`Due date cannot change on ${count} ${count === 1 ? 'exam' : 'exams'}`}</span>
        </h6>
        <p>You can&apos;t take time away from students while they are taking an exam.</p>
        <details className="group">
          <summary className="cursor-pointer text-Text-text-link">
            <span className="group-open:hidden">Show details</span>
            <span className="hidden group-open:inline">Hide details</span>
          </summary>
          {/* Focusable, so the keyboard can scroll a long list */}
          <div
            tabIndex={0}
            role="group"
            aria-label="Affected exams: details"
            className="mt-2 flex max-h-64 flex-col gap-3 overflow-y-auto focus-visible:outline focus-visible:outline-2 focus-visible:outline-Text-text-link"
          >
            {exams.map((exam) => (
              <ExamDetails key={exam.id} exam={exam} />
            ))}
          </div>
        </details>
      </section>
      {otherChanges && (
        <p className="mt-4">
          Your other changes are still on screen, but nothing has been saved yet.
        </p>
      )}
    </Modal>
  );
};

/** Confirms what undoing the refused dates put back. */
export const SaveNotice: React.FC = () => {
  const notice = useSelector(getSaveNotice);
  const dispatch = useDispatch();
  const dismiss = useRef<HTMLButtonElement>(null);

  // Undoing the only unsaved edits removes Save Changes, which would leave the keyboard nowhere
  useEffect(() => {
    if (notice && !document.getElementById(SAVE_BUTTON_ID)) dismiss.current?.focus();
  }, [notice]);

  return (
    <div role="status">
      {notice && (
        <div className="bg-blue-100 text-blue-900 py-2 px-6 mb-1 text-base fixed-top flex flex-row justify-between items-center shadow-lg">
          <span>{notice}</span>
          <button
            ref={dismiss}
            type="button"
            className="btn btn-link"
            onClick={() => dispatch(dismissNotice())}
          >
            Dismiss
          </button>
        </div>
      )}
    </div>
  );
};
