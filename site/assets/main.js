(function () {
  var bar = document.getElementById('progress-bar');
  if (bar) {
    var update = function () {
      var max = document.documentElement.scrollHeight - window.innerHeight;
      bar.style.width = (max > 0 ? (window.scrollY / max) * 100 : 0) + '%';
    };
    window.addEventListener('scroll', update, { passive: true });
    window.addEventListener('resize', update);
    update();
  }

  // Copy buttons: copy the command without the "$ " prompt.
  document.querySelectorAll('.copy-btn[data-copy]').forEach(function (button) {
    button.addEventListener('click', function () {
      var source = document.getElementById(button.getAttribute('data-copy'));
      if (!source || !navigator.clipboard) return;
      var text = source.textContent.split('\n').map(function (line) {
        return line.replace(/^\$ /, '');
      }).join('\n').trim();
      navigator.clipboard.writeText(text).then(function () {
        var label = button.textContent;
        button.textContent = button.getAttribute('data-done') || label;
        button.classList.add('done');
        setTimeout(function () {
          button.textContent = label;
          button.classList.remove('done');
        }, 1600);
      });
    });
  });
})();
