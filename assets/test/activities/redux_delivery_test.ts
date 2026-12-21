import '@testing-library/jest-dom';
import { Dispatch, Store } from 'redux';
import { ActivityContext } from 'components/activities';
import { defaultCATAModel } from 'components/activities/check_all_that_apply/utils';
import {
  FeedbackAction,
  ScoringStrategy,
  makeFeedback,
  makeHint,
} from 'components/activities/types';
import { activityDeliverySlice, setSelection } from 'data/activities/DeliveryState';
import { ActivityDeliveryState, initializeState } from 'data/activities/DeliveryState';
import {
  defaultActivityState,
  initialPartInputs,
  stringToStudentInput,
  studentInputToString,
} from 'data/activities/utils';
import { configureStore } from 'state/store';
import { defaultDeliveryElementProps } from '../utils/activity_mocks';

describe('activity delivery state management', () => {
  const model = defaultCATAModel();
  model.authoring.parts[0].hints.push(makeHint('Hint 1'));
  const context = {
    graded: false,
    surveyId: null,
    groupId: null,
    bibParams: [],
    pageAttemptGuid: '',
    sectionSlug: '',
    userId: 0,
  } as ActivityContext;
  const props = {
    model,
    activitySlug: 'activity-slug',
    state: Object.assign(defaultActivityState(model), { hasMoreHints: false }),
    context,
  };

  const DEFAULT_PART_ID = '1';

  const { onSaveActivity } = defaultDeliveryElementProps;
  const store: Store<ActivityDeliveryState> = configureStore({}, activityDeliverySlice.reducer);
  const dispatch: Dispatch<any> = store.dispatch;

  it('can initialize state', () => {
    dispatch(
      initializeState(props.state, initialPartInputs(props.model, props.state), model, context),
    );
    expect(store.getState().attemptState).toEqual(props.state);
    const partState = store.getState().partState[DEFAULT_PART_ID];
    expect(partState).toBeTruthy();
    expect(partState.hintsShown).toEqual(props.state.parts[0].hints);
    expect(partState.hasMoreHints).toBe(true);
    expect(partState.studentInput).toEqual([]);
  });

  it('can select single choices', () => {
    dispatch(
      initializeState(props.state, initialPartInputs(props.model, props.state), model, context),
    );
    dispatch(setSelection(DEFAULT_PART_ID, model.choices[0].id, onSaveActivity, 'single'));
    expect(store.getState().partState[DEFAULT_PART_ID]?.studentInput).toEqual([
      model.choices[0].id,
    ]);
  });

  it('can select multiple choices', () => {
    dispatch(
      initializeState(props.state, initialPartInputs(props.model, props.state), model, context),
    );
    dispatch(setSelection(DEFAULT_PART_ID, model.choices[0].id, onSaveActivity, 'multiple'));
    dispatch(setSelection(DEFAULT_PART_ID, model.choices[1].id, onSaveActivity, 'multiple'));
    expect(store.getState().partState[DEFAULT_PART_ID]?.studentInput).toEqual([
      model.choices[0].id,
      model.choices[1].id,
    ]);
  });

  it.each([
    { strategy: 1, bankPoints: 2, maxima: [2, 2], score: 1, outOf: 2 },
    { strategy: 1, bankPoints: 2, maxima: [1, 2], score: 1, outOf: 2 },
    {
      strategy: 4,
      bankPoints: null,
      maxima: [2, 2],
      score: 2,
      outOf: 4,
      customScoring: true,
      modelStrategy: ScoringStrategy.average,
    },
    {
      strategy: undefined,
      bankPoints: null,
      maxima: [2, 2],
      score: 1,
      outOf: 2,
      customScoring: true,
      modelStrategy: ScoringStrategy.average,
    },
    {
      strategy: undefined,
      bankPoints: null,
      maxima: [1, 2],
      score: 1,
      outOf: 1,
      customScoring: true,
      modelStrategy: ScoringStrategy.best,
    },
    {
      strategy: undefined,
      bankPoints: null,
      maxima: [2, 2],
      score: 2,
      outOf: 4,
      customScoring: false,
      modelStrategy: ScoringStrategy.average,
    },
  ])(
    'rolls up multipart feedback using strategy $strategy',
    ({ strategy, bankPoints, maxima, score, outOf, customScoring, modelStrategy }) => {
      const parts = [props.state.parts[0], { ...props.state.parts[0], partId: '2' }];
      const state = {
        ...props.state,
        parts,
        partScoringStrategyId: strategy,
        bankAveragePoints: bankPoints,
      };

      dispatch(
        initializeState(
          state,
          initialPartInputs(model, state),
          { ...model, customScoring, scoringStrategy: modelStrategy },
          context,
        ),
      );

      const actions: FeedbackAction[] = parts.map((part, index) => ({
        type: 'FeedbackAction',
        attempt_guid: part.attemptGuid,
        part_id: String(part.partId),
        score: index === 0 ? maxima[index] : 0,
        out_of: maxima[index],
        show_page: null,
        feedback: makeFeedback('Feedback'),
        explanation: null,
      }));

      dispatch(
        activityDeliverySlice.actions.activitySubmissionReceived({ type: 'success', actions }),
      );

      expect(store.getState().attemptState).toMatchObject({ score, outOf });
      expect(store.getState().attemptState.parts.map((part) => part.outOf)).toEqual(maxima);
    },
  );

  it('can convert input to selections used by components and back', () => {
    let selection = [model.choices[0].id];
    expect(studentInputToString(selection)).toEqual(model.choices[0].id);
    selection = model.choices.map((c) => c.id);
    expect(studentInputToString(selection)).toEqual(
      `${model.choices[0].id} ${model.choices[1].id}`,
    );

    let input = '123';
    expect(stringToStudentInput(input)).toEqual(['123']);
    input = '123 456';
    expect(stringToStudentInput(input)).toEqual(['123', '456']);
  });
});
