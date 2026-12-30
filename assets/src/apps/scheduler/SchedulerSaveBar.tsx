import React, {
  ChangeEvent,
  ChangeEventHandler,
  ReactNode,
  useCallback,
  useEffect,
  useRef,
  useState,
} from 'react';
import { useDispatch, useSelector } from 'react-redux';
import { debounce } from 'lodash';
import {
  dateWithTimeLabel,
  dateWithoutTimeLabel,
  stringToDateWithTime,
  stringToDateWithoutTime,
  timezoneAbbreviation,
} from './date-utils';
import { getSelectedItem, hasUnsavedChanges, isSaving } from './schedule-selectors';
import {
  HierarchyItem,
  ScheduleItemType,
  SchedulingType,
  changeScheduleType,
  moveScheduleItem,
} from './scheduler-slice';

interface SaveIndicatorProps {
  onSave: () => void;
  timezone: string;
}

interface PageDetailEditorProps {
  selectedItem: HierarchyItem | null;
  timezone: string;
  dateInputValue: string;
  availableDateInputValue: string;
  onChangeTypeHandler: ChangeEventHandler<HTMLSelectElement>;
  onChangeEndHandler: ChangeEventHandler<HTMLInputElement>;
  onChangeAvailableFromHandler: (event: ChangeEvent<HTMLInputElement> | null) => void;
  dateInputError: string | null;
  availableDateInputError: string | null;
}

const DateRangeView: React.FC<{ selectedItem: HierarchyItem | undefined | null }> = ({
  selectedItem,
}) => {
  if (!selectedItem) return null;

  return (
    <div className="flex flex-row gap-1 flex-grow-0 text-sm">
      <div className="text-ellipsis  overflow-hidden whitespace-nowrap text-right pt-3 mr-2">
        {selectedItem.title}:
      </div>
      <div className="w-52 pt-3">
        {dateWithoutTimeLabel(selectedItem.startDate)} -{' '}
        {dateWithoutTimeLabel(selectedItem.endDate)}
      </div>
    </div>
  );
};

const PageDetailEditor: React.FC<PageDetailEditorProps> = ({
  selectedItem,
  timezone,
  dateInputValue,
  availableDateInputValue,
  onChangeTypeHandler,
  onChangeEndHandler,
  onChangeAvailableFromHandler,
  dateInputError,
  availableDateInputError,
}) => {
  if (!selectedItem) return null;

  const availableTimezoneAbbreviation = timezoneAbbreviation(selectedItem.startDateTime, timezone);
  const endDate =
    selectedItem.scheduling_type === 'due_by' ? selectedItem.endDateTime : selectedItem.endDate;
  const endTimezoneAbbreviation = timezoneAbbreviation(
    endDate instanceof Date
      ? endDate
      : endDate
      ? new Date(Date.UTC(endDate.getFullYear(), endDate.getMonth(), endDate.getDate(), 12))
      : null,
    timezone,
  );

  return (
    <FormRow>
      <ItemTitle>{selectedItem.title}:</ItemTitle>

      <InputColumn>
        {selectedItem.graded && (
          <InputRow>
            <InputLabel>Available From ({availableTimezoneAbbreviation}):</InputLabel>
            <InputField>
              <input
                className="form-control text-sm"
                type="datetime-local"
                onChange={onChangeAvailableFromHandler}
                value={availableDateInputValue}
                aria-invalid={availableDateInputError !== null}
              />
              {availableDateInputError && (
                <div className="text-red-600 text-xs" role="alert">
                  {availableDateInputError}
                </div>
              )}
            </InputField>
          </InputRow>
        )}
        <InputRow>
          <InputLabel>
            <select
              className="form-control text-sm"
              value={selectedItem.scheduling_type}
              onChange={onChangeTypeHandler}
            >
              <option value="read_by">Suggested by ({endTimezoneAbbreviation}):</option>
              <option value="inclass_activity">
                In-Class Activity On ({endTimezoneAbbreviation}):
              </option>
              <option value="due_by">Due By ({endTimezoneAbbreviation}):</option>
            </select>
          </InputLabel>
          <InputField>
            <input
              className="form-control text-sm"
              type={selectedItem.scheduling_type === 'due_by' ? 'datetime-local' : 'date'}
              onChange={onChangeEndHandler}
              value={dateInputValue}
              aria-invalid={dateInputError !== null}
            />
            {dateInputError && (
              <div className="text-red-600 text-xs" role="alert">
                {dateInputError}
              </div>
            )}
          </InputField>
        </InputRow>
      </InputColumn>
    </FormRow>
  );
};

const FormRow: React.FC<{ children: ReactNode }> = ({ children }) => (
  <div className="flex flex-row gap-1 flex-grow-0 text-sm justify-center">{children}</div>
);

const InputColumn: React.FC<{ children: ReactNode }> = ({ children }) => (
  <div className="flex flex-col gap-1 flex-grow-0 my-auto">{children}</div>
);

const ItemTitle: React.FC<{ children: ReactNode }> = ({ children }) => (
  <div className="text-ellipsis text-sm overflow-hidden whitespace-nowrap text-right mr-5 w-40 my-auto font-bold">
    {children}
  </div>
);

const InputRow: React.FC<{ children: ReactNode }> = ({ children }) => (
  <div className="flex flex-row gap-1 flex-grow-0  ">{children}</div>
);

const InputLabel: React.FC<{ children: ReactNode }> = ({ children }) => (
  <div className="w-40 pt-0.5">{children}</div>
);

const InputField: React.FC<{ children: ReactNode }> = ({ children }) => (
  <div className="pt-0.5">{children}</div>
);

export const ScheduleSaveBar: React.FC<SaveIndicatorProps> = ({ onSave, timezone }) => {
  const unsavedChanges = useSelector(hasUnsavedChanges);
  const selectedItem = useSelector(getSelectedItem);
  const saving = useSelector(isSaving);
  const dispatch = useDispatch();
  const [dateInputValue, setDateInputValue] = useState('');
  const [availableDateInputValue, setAvailableDateInputValue] = useState('');
  const [dateInputError, setDateInputError] = useState<string | null>(null);
  const [availableDateInputError, setAvailableDateInputError] = useState<string | null>(null);

  useEffect(() => {
    const parsedValue = selectedItem
      ? selectedItem.scheduling_type === 'due_by'
        ? dateWithTimeLabel(selectedItem.endDateTime, timezone) || ''
        : dateWithoutTimeLabel(selectedItem.endDate) || ''
      : '';

    const parsedAvailableDate =
      selectedItem && selectedItem.graded
        ? dateWithTimeLabel(selectedItem.startDateTime, timezone) || ''
        : '';

    setDateInputValue(parsedValue);
    setAvailableDateInputValue(parsedAvailableDate);
    setDateInputError(null);
    setAvailableDateInputError(null);
  }, [selectedItem, timezone]);

  const debouncedDateUpdate = useRef(
    debounce((parsedNewValue, currentSelectedItem, dateType) => {
      // dateType can be "startDate" or "endDate", since we may have two date fields (depending on the page type)
      // Graded pages can set a date (endDate) and an available-from date (startDate)
      // Non-graded pages can only set a date (endDate)

      if (!currentSelectedItem) return;

      const startDate =
        dateType === 'startDate'
          ? parsedNewValue
          : currentSelectedItem.startDateTime || currentSelectedItem.startDate;

      const endDate =
        dateType === 'endDate'
          ? parsedNewValue
          : currentSelectedItem.endDateTime || currentSelectedItem.endDate;

      dispatch(
        moveScheduleItem({
          itemId: currentSelectedItem.id,
          startDate: startDate,
          endDate: endDate,
        }),
      );
    }, 700),
  ).current;

  useEffect(() => {
    return () => {
      debouncedDateUpdate.cancel();
    };
  }, [debouncedDateUpdate]);

  const onChangeAvailableFromHandler = (e: ChangeEvent<HTMLInputElement>) => {
    const newValue = e.target.value;
    setAvailableDateInputValue(newValue);

    const currentSelectedItem = selectedItem;

    let parsedNewAvailableValue: Date | null = null;
    try {
      parsedNewAvailableValue =
        selectedItem && newValue ? stringToDateWithTime(newValue, timezone) : null;
      setAvailableDateInputError(null);
    } catch (_error) {
      debouncedDateUpdate.cancel();
      setAvailableDateInputError('That time does not exist in the selected timezone.');
      return;
    }

    debouncedDateUpdate(parsedNewAvailableValue, currentSelectedItem, 'startDate');
  };

  const onChangeEndHandler = (e: ChangeEvent<HTMLInputElement>) => {
    const newValue = e.target.value;
    setDateInputValue(newValue);

    const currentSelectedItem = selectedItem;

    let parsedNewValue: Date | ReturnType<typeof stringToDateWithoutTime> | null = null;
    try {
      parsedNewValue =
        selectedItem && newValue
          ? selectedItem.scheduling_type === 'due_by'
            ? stringToDateWithTime(newValue, timezone)
            : stringToDateWithoutTime(newValue)
          : null;
      setDateInputError(null);
    } catch (_error) {
      debouncedDateUpdate.cancel();
      setDateInputError('That time does not exist in the selected timezone.');
      return;
    }

    debouncedDateUpdate(parsedNewValue, currentSelectedItem, 'endDate');
  };

  const onChangeTypeHandler = useCallback(
    (e: React.ChangeEvent<HTMLSelectElement>) => {
      if (!selectedItem) return;
      const newType = e.target.value as SchedulingType;
      dispatch(
        changeScheduleType({
          itemId: selectedItem.id,
          type: newType,
        }),
      );
    },
    [dispatch, selectedItem],
  );

  const pageIsSelected = selectedItem && selectedItem.resource_type_id === ScheduleItemType.Page;
  if (!unsavedChanges && !saving && !pageIsSelected) return null;
  return (
    <div className="fixed p-4 pt-3 bottom-0 left-0 z-50 bg-body w-full flex border-t-gray-300 border-t h-24 dark:bg-slate-800">
      {pageIsSelected || <DateRangeView selectedItem={selectedItem} />}
      {pageIsSelected && (
        <PageDetailEditor
          onChangeEndHandler={onChangeEndHandler}
          onChangeTypeHandler={onChangeTypeHandler}
          onChangeAvailableFromHandler={onChangeAvailableFromHandler}
          selectedItem={selectedItem}
          timezone={timezone}
          dateInputValue={dateInputValue}
          availableDateInputValue={availableDateInputValue}
          dateInputError={dateInputError}
          availableDateInputError={availableDateInputError}
        />
      )}
      <div className="flex-grow" />
      <div className="flex gap-3 justify-center ">
        {saving && (
          <button
            disabled
            className="bg-delivery-primary-700 px-5 py-3 text-delivery-body rounded-md"
          >
            <span className="animate-spin">
              <i className="fa fa-spinner fa-spin"></i>
            </span>
            &nbsp; Saving...
          </button>
        )}
        {unsavedChanges && !saving && (
          <>
            <div className="inline-block pt-3 text-ellipsis text-sm overflow-hidden whitespace-nowrap">
              You have unsaved changes
            </div>
            <button
              className="bg-delivery-primary px-5 py-3 text-delivery-body rounded-md text-ellipsis overflow-hidden whitespace-nowrap h-12"
              onClick={onSave}
            >
              Save Changes
            </button>
          </>
        )}
      </div>
    </div>
  );
};
