// Map сохраняет порядок первого появления моделей, включая чередующиеся шаги.
export function summarizeSteps(steps) {
  const groups = new Map()
  const totals = { pass: 0, fail: 0, error: 0 }

  for (const step of steps) {
    const model = step.model_label
    if (!groups.has(model)) groups.set(model, { model, steps: [] })
    groups.get(model).steps.push(step)

    const counts = step.counts || {}
    totals.pass += counts.PASS || 0
    totals.fail += counts.FAIL || 0
    totals.error += (counts.ERROR || 0) + (counts.UNSCORED || 0) + (counts.SKIPPED || 0)
  }

  return { models: [...groups.values()], totals }
}
