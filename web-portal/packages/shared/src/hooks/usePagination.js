import { useEffect, useMemo, useState } from 'react'
import { DEFAULT_ROWS_PER_PAGE } from '@shared/lib/pagination'

/**
 * Page state for a table, and the slice of rows that page shows.
 *
 * ── WHY THIS EXISTS ─────────────────────────────────────────────────────────
 * Nine tables across the two consoles each kept their own copy of the same
 * five lines: two `useState`s, an effect resetting to page 1 when the filtered
 * total or the page size changes, and a `useMemo` slice. Nine copies is nine
 * chances for one of them to forget the reset — which is the bug that leaves
 * an operator staring at an empty table because they are on page 4 of a set
 * that a search has just cut to six rows.
 *
 * It returns exactly what `TablePagination` takes, so a caller wires the
 * footer with no arithmetic of its own:
 *
 *   const { page, rowsPerPage, pageRows, setPage, setRowsPerPage } =
 *     usePagination(filteredRows)
 *   …
 *   <TablePagination
 *     page={page}
 *     rowsPerPage={rowsPerPage}
 *     totalItems={filteredRows.length}
 *     onPageChange={setPage}
 *     onRowsPerPageChange={setRowsPerPage}
 *     itemLabel="resident"
 *   />
 *
 * The nine existing tables are deliberately NOT converted. They work, their
 * copies agree, and rewriting a working table for internal tidiness buys the
 * operator nothing while risking the one thing they would notice. New call
 * sites use this; the old ones can migrate whenever one of them is open for
 * another reason.
 *
 * @param {Array} rows   The FILTERED rows — what search and the status filter
 *                       left, not what the query returned. Paging a set the
 *                       operator cannot reach makes the footer's count
 *                       disagree with the table.
 */
export function usePagination(rows, initialRowsPerPage = DEFAULT_ROWS_PER_PAGE) {
  const [page, setPage] = useState(1)
  const [rowsPerPage, setRowsPerPage] = useState(initialRowsPerPage)

  const total = rows.length

  // Back to the first page whenever the SET changes under the reader — a
  // search, a filter, a different page size. Keyed on the total rather than on
  // the array identity: a live listener hands back a new array on every
  // snapshot, and resetting the page on each of those would fight an operator
  // reading page 3 of a busy queue.
  useEffect(() => {
    setPage(1)
  }, [total, rowsPerPage])

  const pageRows = useMemo(
    () => rows.slice((page - 1) * rowsPerPage, page * rowsPerPage),
    [rows, page, rowsPerPage],
  )

  return { page, rowsPerPage, pageRows, setPage, setRowsPerPage }
}

export default usePagination
