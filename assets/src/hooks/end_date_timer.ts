/**
 * LiveView registers this hook separately for assessments with only an end date.
 * The absence of gracePeriodInMins selects the final-five-minutes display while
 * keeping the same submission and recovery behavior as a timed assessment.
 */
export { CountdownTimer as EndDateTimer } from './countdown_timer';
