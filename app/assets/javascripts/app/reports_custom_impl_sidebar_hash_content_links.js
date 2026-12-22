// Report results handler for opening documentation within the sidebar
_fpa.reports_custom_handling.add_handler_implementation('sidebar_hash_content_links', function () {

  const $block = this.$block;
  window.setTimeout(function () {

    const target = 'table td[data-col-type] a';
    const is_content_link = function (link) {
      const href = $(link).attr('href');
      return typeof href === 'string' && _fpa.app_paths.app_relative_path(href).indexOf('/content') === 0;
    };
    $(target).filter(function () {
      return is_content_link(this);
    }).each(function (ev) {
      let href = $(this).attr('href');

      $(this)
        .attr('target', '_blank')
        .attr('data-remote', 'true')
        .attr('data-toggle', 'uncollapse')
        .attr('data-target', '#help-sidebar')
        .attr('data-working-target', '#help-sidebar-body')
        .attr('data-orig-href', href);

      // Prevent the outer page reloading
      $(this).parents('.standalone-page-col').attr('data-no-load', 'true');
    })

    $block.on('click', target, function (ev) {
      if (!is_content_link(this)) return;
      let href = $(this).attr('href');
      let hash = href.split('#')[1];
      if (hash) hash = `#${hash}`;
      $('#help-sidebar').collapse('show').attr('data-onload-scrollto', hash);
      ev.preventDefault();
    });
  }, 500);
});


