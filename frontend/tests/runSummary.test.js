import assert from 'node:assert/strict'
import test from 'node:test'
import { summarizeSteps } from '../src/runSummary.js'

test('У прогона без шагов нет моделей и все счётчики равны нулю', () => {
  assert.deepEqual(summarizeSteps([]), {
    models: [],
    totals: { pass: 0, fail: 0, error: 0 },
  })
})

test('Сводка сохраняет порядок моделей и шагов, включая шаги без результатов', () => {
  const first = { model_label: '10', counts: { PASS: 3, ERROR: 2 } }
  const second = { model_label: '2', counts: { FAIL: 1, SKIPPED: 4 } }
  const third = { model_label: '10', counts: { PASS: 2, FAIL: 1, UNSCORED: 1 } }
  const pending = { model_label: '2' }
  assert.deepEqual(summarizeSteps([first, second, third, pending]), {
    models: [
      { model: '10', steps: [first, third] },
      { model: '2', steps: [second, pending] },
    ],
    totals: { pass: 5, fail: 2, error: 7 },
  })
})
