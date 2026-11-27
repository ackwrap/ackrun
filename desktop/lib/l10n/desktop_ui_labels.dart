import 'package:ackwrap_ui/ackwrap_ui.dart';

import 'desktop_language.dart';

String desktopToastLabel(AckwrapToastKind kind) => switch (kind) {
  AckwrapToastKind.success => strings.toastSuccess,
  AckwrapToastKind.error => strings.toastFailure,
  AckwrapToastKind.info => strings.toastNotice,
};

AckwrapPaginationLabels get desktopPaginationLabels => (
  rowsPerPage: strings.rowsPerPage,
  previousPage: strings.previousPage,
  nextPage: strings.nextPage,
  range: strings.pageRange,
  page: strings.pageIndex,
);
