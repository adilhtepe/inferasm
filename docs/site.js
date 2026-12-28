// The landing page (tools/webpage.py): a button of a block of commands copies them.  The
// buttons show only where they can work (site.css: .js .copy).
if (navigator.clipboard) {
  document.documentElement.classList.add("js");
  document.querySelectorAll(".code .copy").forEach(function (button) {
    var label = button.textContent;
    button.addEventListener("click", function () {
      navigator.clipboard.writeText(button.dataset.copy).then(function () {
        button.textContent = button.dataset.done;
        button.classList.add("done");
        setTimeout(function () { button.textContent = label; button.classList.remove("done"); }, 1600);
      }, function () {});
    });
  });
}
