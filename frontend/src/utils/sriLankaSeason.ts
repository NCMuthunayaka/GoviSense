export function getSriLankaSeason(value: string | Date = new Date()): string {
  let year: number
  let month: number

  if (typeof value === "string") {
    const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value)
    if (!match) throw new RangeError("Date must use YYYY-MM-DD format.")
    year = Number(match[1])
    month = Number(match[2])
    const day = Number(match[3])
    const parsed = new Date(Date.UTC(year, month - 1, day))
    if (
      parsed.getUTCFullYear() !== year ||
      parsed.getUTCMonth() !== month - 1 ||
      parsed.getUTCDate() !== day
    ) {
      throw new RangeError("Date is invalid.")
    }
  } else {
    if (!Number.isFinite(value.getTime())) throw new RangeError("Date is invalid.")
    year = value.getFullYear()
    month = value.getMonth() + 1
  }

  if (month >= 9) return `Maha ${year}/${year + 1}`
  if (month <= 2) return `Maha ${year - 1}/${year}`
  return `Yala ${year}`
}

export function localDateInputValue(date = new Date()): string {
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, "0")
  const day = String(date.getDate()).padStart(2, "0")
  return `${year}-${month}-${day}`
}
